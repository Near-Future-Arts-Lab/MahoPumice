import Foundation
import MahoPumiceKit
import Synchronization
import Testing

@MainActor
@Suite("除外の追加・解除")
struct AppModelTests {
    private let spotlight = TestSpotlight()
    private let backup = TestBackup()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: StateStore { StateStore(homeDirectory: directory.path) }

    private func makeModel(_ records: [ExclusionRecord] = []) throws -> AppModel {
        var data = AppData.initial(homeDirectory: directory.path)
        data.records = records
        try store.save(data)
        return AppModel(store: store, spotlight: spotlight, backup: backup)
    }

    @Test("自動更新を停止しても既存の除外と設定を再起動後まで維持する")
    func pausePreservesExclusions() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel([ExclusionRecord(path: "/manual", kind: .manual, excludedAt: Date())])
        backup.excluded.withLock { $0 = ["/manual"] }
        model.pause()
        let saved = store.load()
        #expect(saved.isPaused)
        #expect(saved.records.map(\.path) == ["/manual"])
        #expect(backup.excluded.withLock { $0 } == ["/manual"])
        #expect(spotlight.unregisterCount == 0)
    }

    @Test("もとからある除外は初回の手動追加でも再追加でも後始末の対象にしない")
    func preserveExisting() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = ExclusionRecord(path: "/existing", kind: .existing, excludedAt: Date())
        let model = try makeModel([existing])
        backup.excluded.withLock { $0 = ["/existing", "/outside"] }
        let urls = ["/existing", "/outside", "/manual"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        await model.addManual(urls)
        await model.addManual(urls)
        #expect(model.data.records.map(\.kind) == [.existing, .manual, .existing])
        await model.removeAllExclusions()
        #expect(backup.excluded.withLock { $0 } == ["/existing", "/outside"])
        #expect(model.data.records.isEmpty)
        #expect(spotlight.unregisterCount == 1)
    }

    @Test("Time Machine で失敗した記録を保存し、再起動後に再試行できる")
    func retryAfterRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel()
        await model.addManual(["/ok", "/locked"].map { URL(fileURLWithPath: $0, isDirectory: true) })
        backup.blocked.withLock { $0 = ["/locked"] }
        await model.removeAllExclusions()
        #expect(model.data.isPaused)
        #expect(model.errors.count == 1)
        #expect(store.load().records.map(\.path) == ["/locked"])
        #expect(spotlight.unregisterCount == 0)

        backup.blocked.withLock { $0 = [] }
        let relaunched = AppModel(store: store, spotlight: spotlight, backup: backup)
        await relaunched.removeAllExclusions()
        #expect(store.load().records.isEmpty)
        #expect(backup.excluded.withLock { $0.isEmpty })
        #expect(spotlight.unregisterCount == 1)
    }

    @Test("除外状態が読めないときは手動追加でも探索でも既存の印を引き取らない")
    func unknownBackupState() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let modules = directory.appendingPathComponent("Sites/node_modules")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let model = try makeModel([.init(path: modules.path, kind: .existing, excludedAt: Date())])
        backup.excluded.withLock { $0 = [modules.path] }
        backup.unreadable.withLock { $0 = [modules.path] }
        await model.addManual([modules])
        #expect(model.errors.count == 1)
        await model.scanNow()
        #expect(model.errors.count == 1)
        #expect(model.data.lastScanNewCount == 0)
        #expect(model.data.records.map(\.kind) == [.existing])
        await model.removeAllExclusions()
        #expect(backup.excluded.withLock { $0 } == [modules.path])
    }

    @Test("Spotlight の権限不足や同期失敗では記録と補助プログラムを残す")
    func unavailableHelper() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel()
        await model.addManual([URL(fileURLWithPath: "/managed", isDirectory: true)])
        for state in [SpotlightState.needsFullDiskAccess, .requiresApproval, .failed("error"), .notRegistered] {
            spotlight.syncError = state
            await model.removeAllExclusions()
            #expect(!model.errors.isEmpty)
            #expect(model.spotlightNeedsAttention)
            #expect(store.load().records.map(\.path) == ["/managed"])
            #expect(backup.excluded.withLock { $0 } == ["/managed"])
            #expect(spotlight.unregisterCount == 0)
        }

        spotlight.syncError = nil
        spotlight.hasOtherUsers = true
        await model.removeAllExclusions()
        #expect(model.errors.isEmpty)
        #expect(store.load().records.isEmpty)
        #expect(spotlight.unregisterCount == 0)
    }

    @Test("補助プログラムを使用していない場合は Time Machine だけを解除できる")
    func backupOnly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel()
        spotlight.syncError = .notRegistered
        await model.addManual([URL(fileURLWithPath: "/manual", isDirectory: true)])
        await model.removeAllExclusions()
        #expect(model.errors.isEmpty)
        #expect(store.load().records.isEmpty)
        #expect(backup.excluded.withLock { $0.isEmpty })
        #expect(spotlight.unregisterCount == 0)
    }

    @Test("システム設定の一覧が再取得できても、直前の同期エラーは残す")
    func reportsResyncFailure() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel([.init(path: "/shared", kind: .auto, excludedAt: Date())])
        spotlight.syncError = .failed("同期テスト失敗")
        await model.removeSystemExclusions([.init(kind: .spotlight, path: "/shared", exists: true)])
        #expect(model.spotlightState == .active(managedCount: 0))
        #expect(model.errors.contains { $0.contains("同期テスト失敗") })
    }

    @Test("重複した探索場所と手動追加の再設定失敗を含む探索でも正しく集計し、次回再試行する")
    func scanAndRetry() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let sites = directory.appendingPathComponent("Sites")
        let project = sites.appendingPathComponent("project")
        let modules = project.appendingPathComponent("node_modules")
        let manual = directory.appendingPathComponent("manual")
        for url in [modules, manual] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let model = try makeModel([.init(path: manual.path, kind: .manual, excludedAt: Date())])
        model.addSearchRoots([project])
        backup.blocked.withLock { $0 = [manual.path] }
        await model.scanNow()
        #expect(model.data.lastScanNewCount == 1)
        #expect(model.errors.count == 1)
        #expect(store.load().records.contains { $0.path == manual.path && $0.kind == .manual })
        backup.blocked.withLock { $0 = [] }
        await model.scanNow()
        #expect(model.errors.isEmpty)
        #expect(backup.excluded.withLock { $0 } == [modules.path, manual.path])
    }
}

private final class TestBackup: BackupExclusionManaging {
    let excluded = Mutex<Set<String>>([])
    let blocked = Mutex<Set<String>>([])
    let unreadable = Mutex<Set<String>>([])

    func readExclusion(_ path: String) throws -> Bool {
        if unreadable.withLock({ $0.contains(path) }) { throw CocoaError(.fileReadNoPermission) }
        return excluded.withLock { $0.contains(path) }
    }

    func setExcluded(_ path: String, _ excluded: Bool) throws {
        if blocked.withLock({ $0.contains(path) }) { throw CocoaError(.fileWriteNoPermission) }
        self.excluded.withLock { paths in
            if excluded { paths.insert(path) } else { paths.remove(path) }
        }
    }
}

@MainActor
private final class TestSpotlight: SpotlightServicing {
    var syncError: SpotlightState?
    var hasOtherUsers = false
    var unregisterCount = 0

    func register() throws {}
    func unregister() async throws { unregisterCount += 1 }
    func currentState() async -> SpotlightState { .active(managedCount: 0) }
    func sync(paths: [String], releasingLegacyPaths: [String]) async -> (state: SpotlightState, canUnregisterHelper: Bool) {
        if let syncError { return (syncError, false) }
        return (.active(managedCount: paths.count), paths.isEmpty && !hasOtherUsers)
    }
    func fetchSystemExclusions() async throws -> SystemExclusions { .init(spotlight: [], timeMachine: []) }
    func removeSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { .init(updated: paths, failures: []) }
    func removeTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { .init(updated: paths, failures: []) }
    func addSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { .init(updated: paths, failures: []) }
    func addTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { .init(updated: paths, failures: []) }
}

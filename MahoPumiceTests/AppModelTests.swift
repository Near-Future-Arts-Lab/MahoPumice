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

    /// root 権限が必要な機能は、指定がなければオンの状態から始める
    private func makeModel(_ records: [ExclusionRecord] = [], privileged: Bool? = true, hasManaged: Bool? = nil) throws -> AppModel {
        var data = AppData.initial(homeDirectory: directory.path)
        data.privilegedFeaturesEnabled = privileged
        data.hasManagedSpotlightExclusions = hasManaged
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

    // MARK: - root 権限が必要な機能のオン/オフ

    private let managed = ExclusionRecord(path: "/managed", kind: .auto, excludedAt: Date(timeIntervalSince1970: 100))

    @Test("新規の環境は、ほかのユーザーが補助プログラムを登録済みでもオフから始める")
    func startsOff() {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.isRegistered = true
        let model = AppModel(store: store, spotlight: spotlight, backup: backup)
        #expect(!model.isPrivilegedFeaturesEnabled)
        #expect(model.spotlightState == .off)
        #expect(!model.spotlightNeedsAttention)
    }

    @Test("オン/オフの項目がない state.json は、登録済みか管理中の除外があるときだけオンを引き継ぐ", arguments: [
        (true, Bool?.none, true), (true, false, true), (false, true, true), (false, nil, false), (false, false, false),
    ])
    func inheritsFromOldState(isRegistered: Bool, hasManaged: Bool?, expected: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.isRegistered = isRegistered
        let model = try makeModel([managed], privileged: nil, hasManaged: hasManaged)
        #expect(model.isPrivilegedFeaturesEnabled == expected)
        #expect(model.data.records == [managed])
        // 判定は一度だけ。あとからほかのユーザーが登録しても、オンに変わらない
        #expect(store.load().privilegedFeaturesEnabled == expected)
        #expect(spotlight.calls.isEmpty)
    }

    @Test("オフにした環境は、補助プログラムの登録が残っていてもオフのまま")
    func staysOff() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.isRegistered = true
        #expect(try !makeModel(privileged: false).isPrivilegedFeaturesEnabled)
    }

    @Test("壊れた state.json を初期化したときは、登録済みならオンを引き継ぐ")
    func inheritsAfterBrokenState() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let support = ProductStorage(homeDirectory: directory.path).support
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: support.appendingPathComponent("state.json"))
        spotlight.isRegistered = true
        #expect(AppModel(store: store, spotlight: spotlight, backup: backup).isPrivilegedFeaturesEnabled)
    }

    @Test("オフの間は補助プログラムを呼ばず、Time Machine の自動除外と解除は動く")
    func offNeverCallsHelper() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let modules = directory.appendingPathComponent("Sites/node_modules")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        let model = try makeModel(privileged: false)
        let entries = [SystemExclusionEntry(kind: .spotlight, path: "/a", exists: true), .init(kind: .timeMachine, path: "/a", exists: true)]
        await model.scanNow()
        #expect(backup.excluded.withLock { $0 } == [modules.path])
        await model.registerHelper()
        await model.refreshSpotlightState()
        await model.syncSpotlight()
        await model.refreshSystemExclusions()
        await model.addSystemExclusions(spotlightPaths: ["/a"], timeMachinePaths: ["/a"])
        await model.removeSystemExclusions(entries)
        await model.unexclude(try #require(model.data.records.first))
        await model.restore(try #require(model.data.ignored.first))
        await model.removeAllExclusions()
        #expect(backup.excluded.withLock { $0.isEmpty })
        #expect(model.data.records.isEmpty)
        #expect(model.errors.isEmpty)
        #expect(model.spotlightState == .off)
        #expect(spotlight.calls.isEmpty)
    }

    @Test("オンにすると保存し、補助プログラムを登録して今の記録を反映する")
    func enable() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel([managed], privileged: false)
        await model.enablePrivilegedFeatures()
        #expect(store.load().privilegedFeaturesEnabled == true)
        #expect(spotlight.calls.first == "register")
        #expect(spotlight.syncedPaths == ["/managed"])
        #expect(model.spotlightState == .active(managedCount: 1))
    }

    @Test("オフに戻すと Spotlight の除外と登録だけを外し、Time Machine の印と記録、システム設定側の除外は残す")
    func disable() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel([managed], hasManaged: true)
        backup.excluded.withLock { $0 = ["/managed"] }
        await model.disablePrivilegedFeatures()
        #expect(spotlight.calls == ["sync", "unregister"])
        #expect(spotlight.syncedPaths.isEmpty)
        #expect(spotlight.releasedPaths == ["/managed"])
        #expect(model.spotlightState == .off)
        #expect(model.privilegedFeaturesError == nil)
        #expect(!model.keepsHelperRegistration)
        let saved = store.load()
        #expect(saved.privilegedFeaturesEnabled == false)
        #expect(saved.hasManagedSpotlightExclusions == false)
        #expect(saved.records == [managed])
        #expect(!saved.isPaused)
        #expect(backup.excluded.withLock { $0 } == ["/managed"])
    }

    @Test("Spotlight の除外を外せなければ、オンのまま理由を出して登録も残す", arguments: [
        SpotlightState.needsFullDiskAccess, .requiresApproval, .notRegistered, .failed("テスト失敗"),
    ])
    func disableFailure(state: SpotlightState) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.syncError = state
        let model = try makeModel([managed], hasManaged: true)
        await model.disablePrivilegedFeatures()
        #expect(model.isPrivilegedFeaturesEnabled)
        #expect(store.load().privilegedFeaturesEnabled == true)
        #expect(store.load().hasManagedSpotlightExclusions == true)
        #expect(model.privilegedFeaturesError != nil)
        #expect(model.spotlightState == state)
        #expect(spotlight.unregisterCount == 0)
    }

    @Test("登録を解除できなければ、オンのまま理由を出す")
    func disableUnregisterFailure() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.unregisterError = CocoaError(.featureUnsupported)
        let model = try makeModel([managed], hasManaged: true)
        await model.disablePrivilegedFeatures()
        #expect(store.load().privilegedFeaturesEnabled == true)
        #expect(model.privilegedFeaturesError != nil)
    }

    @Test("ほかのユーザーの管理分が残る間は、登録を維持してオフにする")
    func disableWithOtherUsers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.isRegistered = true
        spotlight.hasOtherUsers = true
        let model = try makeModel([managed], hasManaged: true)
        await model.disablePrivilegedFeatures()
        #expect(store.load().privilegedFeaturesEnabled == false)
        #expect(spotlight.unregisterCount == 0)
        #expect(model.keepsHelperRegistration)
    }

    @Test("許可しないままオフに戻すときは、外す除外がなければ登録を残してオフにする", arguments: [
        SpotlightState.needsFullDiskAccess, .requiresApproval,
    ])
    func disableBeforeApproval(state: SpotlightState) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        spotlight.isRegistered = true
        spotlight.syncError = state
        let model = try makeModel([managed])
        await model.disablePrivilegedFeatures()
        #expect(store.load().privilegedFeaturesEnabled == false)
        #expect(model.privilegedFeaturesError == nil)
        #expect(spotlight.unregisterCount == 0)
        #expect(model.keepsHelperRegistration)
    }

    @Test("「すべて外す」は、最後まで成功したときだけオフに戻す")
    func removeAllTurnsOff() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try makeModel([managed], hasManaged: true)
        backup.blocked.withLock { $0 = ["/managed"] }
        await model.removeAllExclusions()
        #expect(store.load().privilegedFeaturesEnabled == true)
        backup.blocked.withLock { $0 = [] }
        await model.removeAllExclusions()
        #expect(store.load().privilegedFeaturesEnabled == false)
        #expect(model.spotlightState == .off)
        #expect(spotlight.unregisterCount == 1)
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
    var isRegistered = false
    var syncError: SpotlightState?
    var unregisterError: Error?
    var hasOtherUsers = false
    /// 補助プログラムの登録・解除・通信にあたる呼び出し
    private(set) var calls: [String] = []
    private(set) var syncedPaths: [String] = []
    private(set) var releasedPaths: [String] = []
    var unregisterCount: Int { calls.count { $0 == "unregister" } }

    func register() throws { calls.append("register") }
    func unregister() async throws {
        calls.append("unregister")
        if let unregisterError { throw unregisterError }
    }
    func currentState() async -> SpotlightState {
        calls.append("currentState")
        return .active(managedCount: 0)
    }
    func sync(paths: [String], releasingLegacyPaths: [String]) async -> (state: SpotlightState, canUnregisterHelper: Bool) {
        calls.append("sync")
        syncedPaths = paths
        releasedPaths = releasingLegacyPaths
        if let syncError { return (syncError, false) }
        return (.active(managedCount: paths.count), paths.isEmpty && !hasOtherUsers)
    }
    func fetchSystemExclusions() async throws -> SystemExclusions {
        calls.append("fetchSystemExclusions")
        return .init(spotlight: [], timeMachine: [])
    }
    func removeSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { update("removeSpotlight", paths) }
    func removeTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { update("removeTimeMachine", paths) }
    func addSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { update("addSpotlight", paths) }
    func addTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult { update("addTimeMachine", paths) }

    private func update(_ call: String, _ paths: [String]) -> ExclusionUpdateResult {
        calls.append(call)
        return .init(updated: paths, failures: [])
    }
}

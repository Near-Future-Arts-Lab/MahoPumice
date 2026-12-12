import Foundation
import MahoPumiceKit
import Testing

@Suite("Maho Pumice への保存先移行")
struct StorageMigrationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let files = FileManager.default
    private var storage: ProductStorage { ProductStorage(homeDirectory: root.path) }
    private var old: URL { root.appendingPathComponent("Library/Application Support/MacMainte") }
    private var store: StateStore { StateStore(homeDirectory: root.path) }

    @Test("旧版の設定・通知・キャッシュを一度だけ移行し、変更や消去を維持する")
    func userFiles() async throws {
        let oldDomain = "Old.\(UUID().uuidString)"
        let newDomain = "New.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: newDomain))
        defer {
            try? files.removeItem(at: root)
            defaults.removePersistentDomain(forName: oldDomain)
            defaults.removePersistentDomain(forName: newDomain)
        }
        defaults.setPersistentDomain(["lowSpaceThresholdGB": 50, "hasWarnedAboutLowSpace": true,
                                      "unrelatedSetting": true], forName: oldDomain)
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        let cache = root.appendingPathComponent("Library/Caches/MacMainte")
        try files.createDirectory(at: cache.appendingPathComponent("Memory"), withIntermediateDirectories: true)
        var data = AppData.initial(homeDirectory: root.path)
        data.isPaused = true
        data.records = [ExclusionRecord(path: "/test", kind: .manual, excludedAt: Date(timeIntervalSince1970: 100))]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let original = try encoder.encode(data)
        try original.write(to: old.appendingPathComponent("state.json"))
        try Data("report".utf8).write(to: cache.appendingPathComponent("last-report.json"))
        try Data("[]".utf8).write(to: cache.appendingPathComponent("Memory/20000.json"))
        try store.prepareForLaunch(defaults: defaults, legacyDomain: oldDomain)
        #expect(store.load() == data)
        #expect(defaults.integer(forKey: "lowSpaceThresholdGB") == 50)
        #expect(defaults.bool(forKey: "hasWarnedAboutLowSpace"))
        #expect(defaults.object(forKey: "unrelatedSetting") == nil)
        let migrated = root.appendingPathComponent("Library/Caches/Maho Pumice")
        let report = migrated.appendingPathComponent("last-report.json")
        let day = migrated.appendingPathComponent("Memory/20000.json")
        #expect(try Data(contentsOf: report) == Data("report".utf8))
        #expect(files.fileExists(atPath: day.path))
        try await store.diskReports.clear()
        try await store.memoryHistory.clear()
        data.isPaused = false
        try store.save(data)
        defaults.set(0, forKey: "lowSpaceThresholdGB")
        try store.prepareForLaunch(defaults: defaults, legacyDomain: oldDomain)
        #expect(store.load() == data)
        #expect(defaults.integer(forKey: "lowSpaceThresholdGB") == 0)
        #expect(!files.fileExists(atPath: day.path))
        #expect(!files.fileExists(atPath: report.path))
        #expect(try Data(contentsOf: old.appendingPathComponent("state.json")) == original)
        #expect(files.fileExists(atPath: cache.appendingPathComponent("Memory/20000.json").path))
    }

    @Test("破損した旧設定では初期化せず、修復後に再試行できる")
    func retryInvalidState() throws {
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        let state = old.appendingPathComponent("state.json")
        try Data("broken".utf8).write(to: state)
        let domain = "Empty.\(UUID().uuidString)"
        #expect(throws: DecodingError.self) { try store.prepareForLaunch(legacyDomain: domain) }
        #expect(!files.fileExists(atPath: storage.support.appendingPathComponent("state.json").path))
        #expect(try Data(contentsOf: state) == Data("broken".utf8))
        var data = AppData.initial(homeDirectory: root.path)
        data.isPaused = true
        try JSONEncoder().encode(data).write(to: state)
        try store.prepareForLaunch(legacyDomain: domain)
        #expect(store.load().isPaused)
    }

    @Test("既存の新設定を優先し、初回移行時にも上書きしない")
    func preserveNew() throws {
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: old.appendingPathComponent("state.json"))
        var data = AppData.initial(homeDirectory: root.path)
        data.settings.intervalMinutes = 720
        try store.save(data)
        try store.prepareForLaunch(legacyDomain: "Empty.\(UUID().uuidString)")
        #expect(store.load() == data)
    }

    @Test("共有台帳の別ユーザーの管理権とバックアップを引き継ぎ、再移行しない")
    func sharedFiles() throws {
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: old.appendingPathComponent("backups"), withIntermediateDirectories: true)
        let oldLedger = old.appendingPathComponent("spotlight-managed.json")
        let original = Data(#"{"committed":{"managed":["/one","/two"],"requests":{"501":["/one"],"502":["/two"]}}}"#.utf8)
        try original.write(to: oldLedger)
        let backup = "backups/VolumeConfiguration-123.plist"
        try Data("backup".utf8).write(to: old.appendingPathComponent(backup))
        try storage.prepareHelperStorage()
        let target = root.appendingPathComponent("Library/Application Support/Maho Pumice")
        let file = SpotlightConfigurationFile(configurationURL: root.appendingPathComponent("test.plist"),
                                              managedListURL: target.appendingPathComponent("spotlight-managed.json"),
                                              backupDirectory: target.appendingPathComponent("backups"))
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Exclusions": ["/one", "/two"]], format: .binary, options: 0)
        try plist.write(to: file.configurationURL)
        #expect(try file.managedPaths(for: 501) == ["/one"])
        #expect(try file.managedPaths(for: 502) == ["/two"])
        #expect(try Data(contentsOf: target.appendingPathComponent(backup)) == Data("backup".utf8))
        try files.removeItem(at: target.appendingPathComponent(backup))
        _ = try file.apply(desired: [], userID: 501, now: Date())
        try storage.prepareHelperStorage()
        #expect(try file.managedPaths(for: 501).isEmpty)
        #expect(try file.managedPaths(for: 502) == ["/two"])
        #expect(!files.fileExists(atPath: target.appendingPathComponent(backup).path))
        #expect(try Data(contentsOf: oldLedger) == original)
    }

    @Test("補助プログラムの移行でシンボリックリンクをたどらない")
    func rejectSymlink() throws {
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("unrelated")
        try Data("untouched".utf8).write(to: outside)
        try files.createSymbolicLink(at: old.appendingPathComponent("spotlight-managed.json"), withDestinationURL: outside)
        #expect(throws: CocoaError.self) { try storage.prepareHelperStorage() }
        #expect(!files.fileExists(atPath: storage.support.appendingPathComponent("spotlight-managed.json").path))
        #expect(try Data(contentsOf: outside) == Data("untouched".utf8))
    }
}

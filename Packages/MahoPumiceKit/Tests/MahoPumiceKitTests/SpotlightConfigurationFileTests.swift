import Foundation
import Testing
@testable import MahoPumiceKit

@Suite("SpotlightConfigurationFile")
struct SpotlightConfigurationFileTests {
    func makeFile(in dir: TemporaryDirectory) -> SpotlightConfigurationFile {
        SpotlightConfigurationFile(
            configurationURL: dir.url.appendingPathComponent("VolumeConfiguration.plist"),
            managedListURL: dir.url.appendingPathComponent("state/managed.json"),
            backupDirectory: dir.url.appendingPathComponent("state/backups")
        )
    }

    func writeConfiguration(_ dictionary: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        try data.write(to: url)
    }

    func readConfiguration(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func backupCount(_ file: SpotlightConfigurationFile) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: file.backupDirectory.path).count) ?? 0
    }

    @Test("設定ファイルが見えないときは失敗し、新しく作らない")
    func missingConfigurationIsNotCreated() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)

        #expect(!file.canReadConfiguration())
        #expect(throws: SpotlightConfigurationError.configurationUnreadable) {
            try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())
        }
        #expect(!FileManager.default.fileExists(atPath: file.configurationURL.path))
    }

    @Test("除外リストに追加し、ほかの設定は残し、バックアップと管理対象を書く")
    func appliesAndKeepsOtherKeys() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/own"], "Stores": ["id": ["PolicyLevel": "kMDConfigSearchLevelFSSearchOnly"]]], to: file.configurationURL)

        let plan = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())

        let written = try readConfiguration(file.configurationURL)
        #expect(written["Exclusions"] as? [String] == ["/user/own", "/p/a/node_modules"])
        #expect((written["Stores"] as? [String: Any])?["id"] != nil)
        #expect(plan.added == ["/p/a/node_modules"])
        #expect(try file.managedPaths() == ["/p/a/node_modules"])
        #expect(backupCount(file) == 1)
        #expect(file.canReadConfiguration())
    }

    @Test("変化がなければ書き換えもバックアップもしない")
    func noChangeDoesNotWrite() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": [String]()], to: file.configurationURL)

        _ = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())
        let second = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())

        #expect(!second.changed)
        #expect(backupCount(file) == 1)
    }

    @Test("Exclusions がまだなくても作って追加できる")
    func createsExclusionsKey() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Stores": [String: Any]()], to: file.configurationURL)

        _ = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())

        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/p/a/node_modules"])
    }

    @Test("利用者が入れた除外だけを、並び順のまま返す")
    func listsUserExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/b", "/user/a"]], to: file.configurationURL)
        _ = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date())

        #expect(try file.userExclusions() == ["/user/b", "/user/a"])
    }

    @Test("設定ファイルが見えないときは、利用者の除外の一覧も失敗する")
    func userExclusionsNeedReadableConfiguration() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)

        #expect(throws: SpotlightConfigurationError.configurationUnreadable) {
            try file.userExclusions()
        }
    }

    @Test("利用者が入れた除外を外し、アプリの管理分とほかの設定は残す")
    func removesUserExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/a", "/user/b"], "Stores": ["id": ["PolicyLevel": "kMDConfigSearchLevelFSSearchOnly"]]], to: file.configurationURL)
        _ = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date(timeIntervalSince1970: 0))

        // アプリが管理しているものは、指定されても外さない（外すのはアプリの一覧の「解除」）
        let removed = try file.removeUserExclusions(["/user/a", "/p/a/node_modules"], now: Date(timeIntervalSince1970: 60))

        let written = try readConfiguration(file.configurationURL)
        #expect(removed == ["/user/a"])
        #expect(written["Exclusions"] as? [String] == ["/user/b", "/p/a/node_modules"])
        #expect((written["Stores"] as? [String: Any])?["id"] != nil)
        #expect(try file.managedPaths() == ["/p/a/node_modules"])
        #expect(backupCount(file) == 2)
    }

    @Test("外すものが除外リストになければ、書き換えもバックアップもしない")
    func removingUnknownPathsDoesNotWrite() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/a"]], to: file.configurationURL)

        let removed = try file.removeUserExclusions(["/user/missing"], now: Date())

        #expect(removed.isEmpty)
        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/user/a"])
        #expect(backupCount(file) == 0)
    }

    @Test("利用者の除外として末尾に足し、アプリの管理対象にはしない")
    func addsUserExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/a"], "Stores": ["id": ["PolicyLevel": "kMDConfigSearchLevelFSSearchOnly"]]], to: file.configurationURL)

        let added = try file.addUserExclusions(["/user/c", "/user/b"], now: Date())

        let written = try readConfiguration(file.configurationURL)
        #expect(added == ["/user/b", "/user/c"])
        #expect(written["Exclusions"] as? [String] == ["/user/a", "/user/b", "/user/c"])
        #expect((written["Stores"] as? [String: Any])?["id"] != nil)
        #expect(try file.managedPaths().isEmpty)
        #expect(backupCount(file) == 1)
    }

    @Test("アプリが管理しているものは利用者の除外に移し、アプリが要らなくなっても残す")
    func takesOverManagedExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": [String]()], to: file.configurationURL)
        _ = try file.apply(desired: ["/p/a/node_modules"], userID: 501, now: Date(timeIntervalSince1970: 0))

        let added = try file.addUserExclusions(["/p/a/node_modules"], now: Date(timeIntervalSince1970: 60))

        #expect(added == ["/p/a/node_modules"])
        #expect(try file.managedPaths().isEmpty)
        // 除外リストはもう入っているので書き換えない
        #expect(backupCount(file) == 1)

        _ = try file.apply(desired: [], userID: 501, now: Date(timeIntervalSince1970: 120))
        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/p/a/node_modules"])
    }

    @Test("すでに利用者の除外にあるものは、書き換えもバックアップもしない")
    func addingExistingUserExclusionDoesNotWrite() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/a"]], to: file.configurationURL)

        let added = try file.addUserExclusions(["/user/a"], now: Date())

        #expect(added.isEmpty)
        #expect(backupCount(file) == 0)
    }

    @Test("バックアップは新しいものから決まった数だけ残す")
    func prunesOldBackups() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": [String]()], to: file.configurationURL)

        for index in 0..<5 {
            _ = try file.apply(desired: ["/p/\(index)/node_modules"], userID: 501, now: Date(timeIntervalSince1970: Double(index) * 60))
        }

        #expect(backupCount(file) == 3)
    }
}

extension SpotlightConfigurationFileTests {
    @Test("他のユーザーの除外と共有パスは最後のユーザーが解除するまで維持する")
    func separateUsers() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user"]], to: file.configurationURL)
        _ = try file.apply(desired: ["/a", "/shared"], userID: 501, now: Date())
        let second = try file.apply(desired: ["/b", "/shared"], userID: 502, now: Date())
        #expect(second.removed.isEmpty)
        #expect(try file.managedPaths(for: 501) == ["/a", "/shared"])
        #expect(try file.managedPaths(for: 502) == ["/b", "/shared"])
        #expect(try file.userExclusions() == ["/user"])

        let firstCleanup = try file.apply(desired: [], userID: 501, releasingLegacyPaths: ["/a", "/shared"], now: Date())
        #expect(firstCleanup.removed == ["/a"])
        #expect(!firstCleanup.canUnregisterHelper)
        #expect(try file.managedPaths() == ["/b", "/shared"])
        let lastCleanup = try file.apply(desired: [], userID: 502, now: Date())
        #expect(lastCleanup.exclusions == ["/user"])
        #expect(lastCleanup.canUnregisterHelper)
    }

    @Test("旧版の管理記録は所有者がわかった分だけ移行し、無関係なパスは外さない")
    func migratesLegacyPaths() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/a", "/b", "/c", "/user"]], to: file.configurationURL)
        try dir.makeDirectory("state")
        try JSONEncoder().encode(["/a", "/b", "/c"]).write(to: file.managedListURL)

        let initial = try file.apply(desired: ["/a"], userID: 501, now: Date())
        #expect(!initial.changed)
        #expect(try file.managedPaths(for: 501) == ["/a"])
        let cleanup = try file.apply(desired: [], userID: 501, now: Date())
        #expect(cleanup.exclusions == ["/b", "/c", "/user"])
        #expect(!cleanup.canUnregisterHelper)
        let next = try file.apply(desired: [], userID: 502, releasingLegacyPaths: ["/b"], now: Date())
        #expect(next.removed == ["/b"])
        #expect(try file.managedPaths() == ["/c"])
        #expect(try file.userExclusions() == ["/user"])
    }

    @Test("利用者の除外を外しても、別のアカウントが同期したパスは除外のまま")
    func removalRespectsOtherRequests() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/shared"]], to: file.configurationURL)
        _ = try file.apply(desired: ["/shared"], userID: 501, now: Date())
        #expect(try file.managedPaths().isEmpty)
        #expect(try file.removeUserExclusions(["/shared"], now: Date()) == ["/shared"])
        #expect(try file.managedPaths(for: 501) == ["/shared"])
        #expect(backupCount(file) == 0)
        let second = try file.apply(desired: [], userID: 502, now: Date())
        #expect(second.exclusions == ["/shared"])
        #expect(!second.canUnregisterHelper)
    }

    @Test("Exclusions の型が不正なときは読み書きを止め、元の設定を残す")
    func rejectsInvalidExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/preserve", 1] as [Any]], to: file.configurationURL)
        let original = try Data(contentsOf: file.configurationURL)
        #expect(!file.canReadConfiguration())
        #expect(throws: SpotlightConfigurationError.invalidFormat) { try file.userExclusions() }
        #expect(throws: SpotlightConfigurationError.invalidFormat) { try file.addUserExclusions(["/new"], now: Date()) }
        #expect(throws: SpotlightConfigurationError.invalidFormat) { try file.removeUserExclusions(["/preserve"], now: Date()) }
        #expect(throws: SpotlightConfigurationError.invalidFormat) {
            try file.apply(desired: ["/new"], userID: 501, now: Date())
        }
        #expect(try Data(contentsOf: file.configurationURL) == original)
        #expect(backupCount(file) == 0)
    }

    @Test("壊れた管理記録を空として扱わない")
    func rejectsInvalidManagedList() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/existing"]], to: file.configurationURL)
        try dir.makeFile("state/managed.json", contents: "broken")
        #expect(throws: SpotlightConfigurationError.invalidManagedList) {
            try file.apply(desired: ["/new"], userID: 501, now: Date())
        }
        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/existing"])
        #expect(try Data(contentsOf: file.managedListURL) == Data("broken".utf8))
    }

    @Test("管理記録を保存できないときは設定を先に変更しない")
    func blockedLedgerWrite() throws {
        let dir = try TemporaryDirectory()
        var file = makeFile(in: dir)
        file.backupDirectory = dir.url.appendingPathComponent("backups")
        try writeConfiguration(["Exclusions": ["/existing"]], to: file.configurationURL)
        let state = try dir.makeDirectory("state")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: state)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: state) }
        #expect(throws: (any Error).self) { try file.apply(desired: ["/new"], userID: 501, now: Date()) }
        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/existing"])
        #expect(backupCount(file) == 0)
    }

    @Test("plist 更新の直前・直後に中断しても実際の設定に合わせて管理記録を復旧する", arguments: [false, true])
    func recoversInterruptedCommit(written: Bool) throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        let old = SpotlightOwnership(managed: ["/old"], requests: ["501": ["/old"]])
        let next = SpotlightOwnership(managed: ["/new"], requests: ["501": ["/new"]])
        let pending = SpotlightLedger.Pending(next: next, added: ["/new"], removed: ["/old"])
        try SpotlightLedger(committed: old, pending: pending).save(to: file.managedListURL)
        let path = written ? "/new" : "/old"
        try writeConfiguration(["Exclusions": ["/user", path]], to: file.configurationURL)
        #expect(try file.managedPaths(for: 501) == [path])
        #expect(try file.userExclusions() == ["/user"])
        let cleanup = try file.apply(desired: [], userID: 501, now: Date())
        #expect(cleanup.removed == [path])
        #expect(cleanup.exclusions == ["/user"])
    }

    @Test("中断中に外部から除外が変更され、更新の成否が不明なら設定と管理記録を両方残す")
    func preservesAmbiguousRecovery() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        let old = SpotlightOwnership(managed: ["/old"], requests: ["501": ["/old"]])
        let next = SpotlightOwnership(managed: ["/new"], requests: ["501": ["/new"]])
        let pending = SpotlightLedger.Pending(next: next, added: ["/new"], removed: ["/old"])
        try SpotlightLedger(committed: old, pending: pending).save(to: file.managedListURL)
        try writeConfiguration(["Exclusions": ["/old", "/new"]], to: file.configurationURL)
        let original = try Data(contentsOf: file.managedListURL)

        #expect(throws: SpotlightConfigurationError.recoveryConflict) {
            try file.apply(desired: [], userID: 501, now: Date())
        }
        #expect(try Data(contentsOf: file.managedListURL) == original)
        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/old", "/new"])
    }
}

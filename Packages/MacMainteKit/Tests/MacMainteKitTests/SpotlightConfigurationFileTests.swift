import Foundation
import Testing
@testable import MacMainteKit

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
            try file.apply(desired: ["/p/a/node_modules"], now: Date())
        }
        #expect(!FileManager.default.fileExists(atPath: file.configurationURL.path))
    }

    @Test("除外リストに追加し、ほかの設定は残し、バックアップと管理対象を書く")
    func appliesAndKeepsOtherKeys() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/own"], "Stores": ["id": ["PolicyLevel": "kMDConfigSearchLevelFSSearchOnly"]]], to: file.configurationURL)

        let plan = try file.apply(desired: ["/p/a/node_modules"], now: Date())

        let written = try readConfiguration(file.configurationURL)
        #expect(written["Exclusions"] as? [String] == ["/user/own", "/p/a/node_modules"])
        #expect((written["Stores"] as? [String: Any])?["id"] != nil)
        #expect(plan.added == ["/p/a/node_modules"])
        #expect(file.managedPaths() == ["/p/a/node_modules"])
        #expect(backupCount(file) == 1)
        #expect(file.canReadConfiguration())
    }

    @Test("変化がなければ書き換えもバックアップもしない")
    func noChangeDoesNotWrite() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": [String]()], to: file.configurationURL)

        _ = try file.apply(desired: ["/p/a/node_modules"], now: Date())
        let second = try file.apply(desired: ["/p/a/node_modules"], now: Date())

        #expect(!second.changed)
        #expect(backupCount(file) == 1)
    }

    @Test("Exclusions がまだなくても作って追加できる")
    func createsExclusionsKey() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Stores": [String: Any]()], to: file.configurationURL)

        _ = try file.apply(desired: ["/p/a/node_modules"], now: Date())

        #expect(try readConfiguration(file.configurationURL)["Exclusions"] as? [String] == ["/p/a/node_modules"])
    }

    @Test("利用者が入れた除外だけを、並び順のまま返す")
    func listsUserExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": ["/user/b", "/user/a"]], to: file.configurationURL)
        _ = try file.apply(desired: ["/p/a/node_modules"], now: Date())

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
        _ = try file.apply(desired: ["/p/a/node_modules"], now: Date(timeIntervalSince1970: 0))

        // アプリが管理しているものは、指定されても外さない（外すのはアプリの一覧の「解除」）
        let removed = try file.removeUserExclusions(["/user/a", "/p/a/node_modules"], now: Date(timeIntervalSince1970: 60))

        let written = try readConfiguration(file.configurationURL)
        #expect(removed == ["/user/a"])
        #expect(written["Exclusions"] as? [String] == ["/user/b", "/p/a/node_modules"])
        #expect((written["Stores"] as? [String: Any])?["id"] != nil)
        #expect(file.managedPaths() == ["/p/a/node_modules"])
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
        #expect(file.managedPaths().isEmpty)
        #expect(backupCount(file) == 1)
    }

    @Test("アプリが管理しているものは利用者の除外に移し、アプリが要らなくなっても残す")
    func takesOverManagedExclusions() throws {
        let dir = try TemporaryDirectory()
        let file = makeFile(in: dir)
        try writeConfiguration(["Exclusions": [String]()], to: file.configurationURL)
        _ = try file.apply(desired: ["/p/a/node_modules"], now: Date(timeIntervalSince1970: 0))

        let added = try file.addUserExclusions(["/p/a/node_modules"], now: Date(timeIntervalSince1970: 60))

        #expect(added == ["/p/a/node_modules"])
        #expect(file.managedPaths().isEmpty)
        // 除外リストはもう入っているので書き換えない
        #expect(backupCount(file) == 1)

        _ = try file.apply(desired: [], now: Date(timeIntervalSince1970: 120))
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
            _ = try file.apply(desired: ["/p/\(index)/node_modules"], now: Date(timeIntervalSince1970: Double(index) * 60))
        }

        #expect(backupCount(file) == 3)
    }
}

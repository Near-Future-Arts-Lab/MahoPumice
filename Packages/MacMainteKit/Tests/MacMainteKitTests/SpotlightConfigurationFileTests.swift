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

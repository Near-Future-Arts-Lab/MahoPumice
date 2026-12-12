import Foundation
import Testing
@testable import MahoPumiceKit

@Suite("ゴミ箱に移動できる成果物")
struct DiskArtifactTests {
    @Test("プロジェクトの裏付けがある成果物だけを許可し、保存したデータでは許可しない")
    func approvalScope() throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("Sites/Demo/package.json")
        try dir.makeFile("Sites/Demo/node_modules/test")
        try dir.makeFile("Sites/Other/.next/test")
        try dir.makeFile("Library/Caches/test")
        let scanner = DiskUsageScanner(home: dir.path, minimumCandidateBytes: 1)
        let result = try scanner.scan(root: dir.url)
        let items = result.candidates.filter(\.canMoveToTrash)
        #expect(result.candidates.count == 3)
        #expect(items.count == 1)
        let original = try #require(items.first)
        #expect(try original.validatedTrashURL().path == dir.path + "/Sites/Demo/node_modules")
        let restored = try JSONDecoder().decode(DiskReport.self, from: JSONEncoder().encode(result))
        #expect(restored.candidates.allSatisfy { !$0.canMoveToTrash })
        let direct = try scanner.scan(root: URL(fileURLWithPath: original.path))
        #expect(direct.candidates.first?.canMoveToTrash == false)
    }

    @Test("移動前に別のフォルダやシンボリックリンクに変わったら拒否する")
    func replaced() throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("p/Cargo.toml")
        try dir.makeFile("p/target/out")
        let report = try DiskUsageScanner(home: dir.path, minimumCandidateBytes: 1).scan(root: dir.url)
        let item = try #require(report.candidates.first)
        let existing = try item.validatedTrashURL()
        let saved = dir.url.appendingPathComponent("old")
        try FileManager.default.moveItem(at: existing, to: saved)
        try dir.makeDirectory("p/target")
        #expect(throws: (any Error).self) { try item.validatedTrashURL() }
        try FileManager.default.removeItem(at: existing)
        try FileManager.default.createSymbolicLink(at: existing, withDestinationURL: saved)
        #expect(throws: (any Error).self) { try item.validatedTrashURL() }
    }
}

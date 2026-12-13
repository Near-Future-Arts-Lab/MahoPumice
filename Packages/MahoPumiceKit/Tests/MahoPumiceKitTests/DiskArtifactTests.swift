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

    @Test("保存した結果は今の状態で照合し直し、裏付けがあるものだけ移動を許可する")
    func reverifyRestored() throws {
        let dir = try TemporaryDirectory()
        try dir.makeFile("Sites/Demo/package.json")
        try dir.makeFile("Sites/Demo/node_modules/test")
        try dir.makeFile("Sites/Gone/package.json")
        try dir.makeFile("Sites/Gone/node_modules/test")
        try dir.makeFile("Sites/Other/.next/test")
        try dir.makeFile("Library/Caches/test")
        let result = try DiskUsageScanner(home: dir.path, minimumCandidateBytes: 1).scan(root: dir.url)
        let restored = try JSONDecoder().decode(DiskReport.self, from: JSONEncoder().encode(result))
        // 保存後にプロジェクトの裏付けがなくなった場合は許可しない。
        try FileManager.default.removeItem(atPath: dir.path + "/Sites/Gone/package.json")
        let movable = restored.candidates.map { $0.reverified() }.filter(\.canMoveToTrash)
        #expect(movable.map(\.path) == [dir.path + "/Sites/Demo/node_modules"])
        #expect(try movable.first?.validatedTrashURL().path == dir.path + "/Sites/Demo/node_modules")
        #expect(restored.candidates.filter(\.kind.isMovableArtifact).count == 3)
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

@Suite("ゴミ箱に移動した分を結果から差し引く")
struct DiskReportRemovalTests {
    private func folder(_ path: String, _ bytes: Int64, _ children: [DiskFolder] = []) -> DiskFolder {
        DiskFolder(path: path, bytes: bytes, category: .code, children: children)
    }

    @Test("移動したフォルダと中の候補を外し、上の階層の容量から差し引く")
    func removing() {
        let scannedAt = Date(timeIntervalSince1970: 1000)
        let report = DiskReport(
            root: folder("/h", 100, [
                folder("/h/a", 60, [folder("/h/a/node_modules", 40, [folder("/h/a/node_modules/x", 30)])]),
                folder("/h/b", 40),
            ]),
            space: nil, scannedAt: scannedAt, elapsed: 5, skippedCount: 0,
            candidates: [
                DiskCandidate(path: "/h/a/node_modules", kind: .modules, bytes: 40),
                DiskCandidate(path: "/h/a/node_modules/y/node_modules", kind: .modules, bytes: 5),
                DiskCandidate(path: "/h/b/target", kind: .rustTarget, bytes: 10),
                DiskCandidate(path: "/h/ab/target", kind: .rustTarget, bytes: 7),
            ],
            trackedSizes: ["/h/a/node_modules/z": 3, "/h/b": 40, "/h/ab": 7]
        )

        let updated = report.removing(["/h/a/node_modules", "/h/b/target"])

        #expect(updated.root.bytes == 50)
        #expect(updated.root.children.map(\.path) == ["/h/a", "/h/b"])
        #expect(updated.root.children.map(\.bytes) == [20, 30])
        #expect(updated.root.children[0].children.isEmpty)
        #expect(updated.candidates.map(\.path) == ["/h/ab/target"])
        #expect(updated.trackedSizes == ["/h/b": 30, "/h/ab": 7])
        #expect(updated.scannedAt == scannedAt)
    }
}

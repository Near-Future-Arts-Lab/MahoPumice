import Foundation
import MahoPumiceKit
import Testing

@Suite("成果物の個別移動")
struct ArtifactTrashTests {
    @Test("置き換えられた項目と固定パスを操作せず、成功と失敗を個別に報告する")
    func partialFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        for path in ["project/node_modules", "project/.next", "project/.turbo", "Library/Caches"] {
            let folder = root.appendingPathComponent(path)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4096).write(to: folder.appendingPathComponent("test"))
        }
        try Data().write(to: root.appendingPathComponent("project/package.json"))
        let report = try DiskUsageScanner(home: root.path, minimumCandidateBytes: 1).scan(root: root)
        try fm.moveItem(at: root.appendingPathComponent("project/.next"), to: root.appendingPathComponent("moved"))
        var calls: [String] = []
        let result = ArtifactTrash.move(report.candidates) { url in
            calls.append(url.lastPathComponent)
            if url.lastPathComponent == ".turbo" { throw CocoaError(.fileWriteNoPermission) }
        }
        #expect(calls.sorted() == [".turbo", "node_modules"])
        #expect(result.movedPaths == [root.appendingPathComponent("project/node_modules").path])
        #expect(result.failures.count == 3)
    }
}

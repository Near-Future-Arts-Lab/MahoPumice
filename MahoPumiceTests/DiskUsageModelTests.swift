import Foundation
import MahoPumiceKit
import Testing

@MainActor
@Suite("容量レポートと除外の連携")
struct DiskUsageModelTests {
    @Test("深い除外の容量を保存し、復元・消去しても設定ファイルは維持する")
    func restoreAndClear() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? FileManager.default.removeItem(at: root) }
        let deep = root.appendingPathComponent("a/b/c/d/e/f/omitted")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 8192).write(to: deep.appendingPathComponent("data"))
        let settings = StateStore(homeDirectory: root.path)
        let initial = AppData.initial(homeDirectory: root.path)
        try settings.save(initial)
        let store = settings.diskReports
        let report = try DiskUsageScanner().scan(root: root, tracking: [deep.path])
        try await store.save(report)
        let disk = DiskUsageModel(store: store)
        await disk.restore()
        #expect(disk.isRestored)
        #expect(disk.report?.root.path == root.path)
        #expect((disk.folderSizes[deep.path] ?? 0) > 0)
        await disk.clear()
        #expect(disk.report == nil)
        #expect(disk.folderSizes.isEmpty)
        #expect(await store.load() == nil)
        #expect(settings.load() == initial)
    }

    @Test("親子の除外は二重に数えず、未計測とゼロを区別する")
    func overlappingPaths() {
        let result = ExclusionSizeSummary(
            paths: ["/work", "/work/a/b", "/work2", "/empty", "/unknown"],
            sizes: ["/work": 100, "/work/a/b": 50, "/work2": 30, "/empty": 0]
        )
        #expect(result.measured == 4)
        #expect(result.bytes == 130)
    }
}

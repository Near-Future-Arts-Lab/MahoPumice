import Darwin
import Foundation
import Testing
@testable import MahoPumiceKit

@Suite("ディスク使用量")
struct DiskUsageTests {
    @Test("選択したフォルダからの探索でもホーム基準の固定パスを混同しない")
    func selectedFolder() throws {
        let home = try TemporaryDirectory()
        try home.makeFile("Sites/Demo/node_modules/a")
        try home.makeFile("Sites/Demo/node_modules/nested/node_modules/b")
        try home.makeFile("Sites/Library/Caches/not-a-cache")
        try home.makeFile("Sites/Downloads/important")
        try home.makeFile("Sites/target/user-data")
        try home.makeFile("Sites/Rust/target/out")
        try home.makeFile("Sites/Rust/Cargo.toml")
        let root = home.url.appendingPathComponent("Sites")
        let report = try DiskUsageScanner(home: home.path, minimumCandidateBytes: 1).scan(root: root)
        #expect(Set(report.candidates.map(\.path)) == [root.path + "/Demo/node_modules", root.path + "/Rust/target"])
        #expect(report.root.children.first { $0.name == "Rust" }?.category == .code)
        #expect(report.root.otherBytes >= 0)
    }

    @Test("固定の場所と成果物を区別し、ツール本体や親候補の内側は重複して提案しない")
    func candidates() throws {
        let home = try TemporaryDirectory()
        let names = ["Library/Caches", "Library/Developer/Xcode/iOS DeviceSupport", ".cache/uv",
                     ".cache/huggingface", "Sites/demo/.next", "Sites/demo/.turbo", "Downloads/demo/node_modules",
                     "Library/Tool/node_modules", ".vscode/node_modules", "Demo.app/Contents/node_modules",
                     "Sites/.git/node_modules", "Sites/a/b/c/d/e/f/node_modules"]
        for name in names { try home.makeFile(name + "/data") }
        let report = try DiskUsageScanner(home: home.path, minimumCandidateBytes: 1).scan(root: home.url)
        #expect(Set(report.candidates.map(\.kind)) == [.appCaches, .deviceSupport, .toolCache, .huggingFace, .next, .turbo, .downloads])
        #expect(report.candidates.count == 7)
        #expect(report.root.bytes >= report.candidates.reduce(0) { $0 + $1.bytes })
        #expect(try DiskUsageScanner(home: home.path).scan(root: home.url).candidates.isEmpty)
    }

    @Test("参照リンクをたどらず、ハードリンクを1回だけ数える")
    func links() throws {
        let dir = try TemporaryDirectory()
        let outside = try TemporaryDirectory()
        try dir.makeFile("a/data", contents: String(repeating: "a", count: 128 * 1024))
        try dir.makeDirectory("b")
        try outside.makeFile("Demo/node_modules/test")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: dir.path + "/link", withDestinationPath: outside.path)
        let scanner = DiskUsageScanner(home: dir.path, minimumCandidateBytes: 1)
        let before = try scanner.scan(root: dir.url)
        try fm.linkItem(atPath: dir.path + "/a/data", toPath: dir.path + "/b/linked")
        let after = try scanner.scan(root: dir.url)
        #expect(before.root.bytes > 0)
        #expect(before.root.bytes == after.root.bytes)
        #expect(after.candidates.isEmpty)
        #expect(throws: (any Error).self) { try scanner.scan(root: dir.url.appendingPathComponent("link")) }
    }

    @Test("表示上限を超えても全件を集計し、深い成果物も一覧に残す")
    func pruning() throws {
        let dir = try TemporaryDirectory()
        for i in 0..<45 { try dir.makeFile("P\(i)/a/b/c/d/node_modules/file") }
        let report = try DiskUsageScanner(home: dir.path, minimumCandidateBytes: 8192).scan(root: dir.url)
        #expect(report.root.children.count == 40)
        #expect(report.root.otherBytes > 0)
        #expect(report.candidates.count == 45)
    }

    @Test("読めない子は飛ばし、読めない起点や中止は完了扱いにしない")
    func failures() async throws {
        let dir = try TemporaryDirectory()
        let locked = try dir.makeDirectory("locked")
        try dir.makeFile("accessible/test")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let scanner = DiskUsageScanner(home: dir.path)
        let report = try scanner.scan(root: dir.url)
        #expect(report.skippedCount == 1)
        #expect(report.root.children.map(\.name) == ["accessible"])
        #expect(throws: (any Error).self) { try scanner.scan(root: URL(fileURLWithPath: locked)) }
        let root = dir.url
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try scanner.scan(root: root)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

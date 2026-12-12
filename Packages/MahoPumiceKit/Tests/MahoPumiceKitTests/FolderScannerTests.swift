import Foundation
import Testing
@testable import MahoPumiceKit

@Suite("FolderScanner")
struct FolderScannerTests {
    let names: Set<String> = ["node_modules", ".claude"]

    func foundPaths(_ result: ScanResult) -> [String] {
        result.found.map(\.path)
    }

    @Test("一致したフォルダを深さに関係なく見つけ、その中には潜らない")
    func findsMatchesAndDoesNotDescend() throws {
        let dir = try TemporaryDirectory()
        let projectA = try dir.makeDirectory("a/node_modules")
        try dir.makeDirectory("a/node_modules/pkg/node_modules")
        let claude = try dir.makeDirectory("b/deep/proj/.claude")
        try dir.makeDirectory("b/deep/proj/.claude/worktrees/x/node_modules")
        let monorepo = try dir.makeDirectory("c/packages/web/node_modules")

        let result = FolderScanner(targetNames: names, skippedPaths: []).scan(roots: [dir.path])

        #expect(foundPaths(result) == [projectA, claude, monorepo].sorted())
        #expect(result.unreadableRoots.isEmpty)
    }

    @Test(".git の中には潜らない")
    func skipsGitDirectories() throws {
        let dir = try TemporaryDirectory()
        try dir.makeDirectory("proj/.git/modules/node_modules")
        let real = try dir.makeDirectory("proj/node_modules")

        let result = FolderScanner(targetNames: names, skippedPaths: []).scan(roots: [dir.path])

        #expect(foundPaths(result) == [real])
    }

    @Test("シンボリックリンクはたどらず、リンク自体も対象にしない")
    func doesNotFollowSymlinks() throws {
        let dir = try TemporaryDirectory()
        let outside = try TemporaryDirectory()
        try outside.makeDirectory("other/node_modules")
        let fm = FileManager.default
        try fm.createDirectory(atPath: dir.path + "/proj", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dir.path + "/proj/linked", withDestinationPath: outside.path + "/other")
        try fm.createSymbolicLink(atPath: dir.path + "/proj/node_modules", withDestinationPath: outside.path + "/other/node_modules")

        let result = FolderScanner(targetNames: names, skippedPaths: []).scan(roots: [dir.path])

        #expect(foundPaths(result).isEmpty)
    }

    @Test("指定した場所とパッケージ（.app など）の中には潜らない")
    func skipsConfiguredPathsAndPackages() throws {
        let dir = try TemporaryDirectory()
        let library = try dir.makeDirectory("Library")
        try dir.makeDirectory("Library/Caches/node_modules")
        try dir.makeDirectory("Build/Some.app/Contents/Resources/node_modules")
        let real = try dir.makeDirectory("proj/node_modules")

        let result = FolderScanner(targetNames: names, skippedPaths: [library]).scan(roots: [dir.path])

        #expect(foundPaths(result) == [real])
    }

    @Test("読めない探す場所は unreadableRoots に入り、存在しない場所は無視する")
    func reportsUnreadableRoots() throws {
        let dir = try TemporaryDirectory()
        let locked = try dir.makeDirectory("locked")
        try dir.makeDirectory("locked/node_modules")
        let readable = try dir.makeDirectory("open")
        let real = try dir.makeDirectory("open/node_modules")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }

        let result = FolderScanner(targetNames: names, skippedPaths: [])
            .scan(roots: [locked, readable, dir.path + "/missing"])

        #expect(foundPaths(result) == [real])
        #expect(result.unreadableRoots == [locked])
    }
}

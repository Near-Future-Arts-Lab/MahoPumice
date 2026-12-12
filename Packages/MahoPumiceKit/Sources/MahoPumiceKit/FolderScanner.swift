import Darwin
import Foundation
import Synchronization

/// 探す場所の中から、除外名に一致するフォルダを探す
public struct FolderScanner: Sendable {
    public var targetNames: Set<String>
    /// 中まで探さない場所（~/Library など）
    public var skippedPaths: Set<String>

    public init(targetNames: Set<String>, skippedPaths: Set<String>) {
        self.targetNames = targetNames
        self.skippedPaths = skippedPaths
    }

    public func scan(roots: [String]) -> ScanResult {
        var found: [FoundFolder] = []
        var unreadableRoots: [String] = []
        for root in roots {
            switch scan(root: root) {
            case .found(let folders): found.append(contentsOf: folders)
            case .unreadable: unreadableRoots.append(root)
            case .missing: break
            }
        }
        return ScanResult(found: found.sorted { $0.path < $1.path }, unreadableRoots: unreadableRoots)
    }

    private enum RootResult {
        case found([FoundFolder])
        case unreadable
        case missing
    }

    private func scan(root rawRoot: String) -> RootResult {
        let root = rawRoot.count > 1 && rawRoot.hasSuffix("/") ? String(rawRoot.dropLast()) : rawRoot
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        // 存在するのに中を読めない場所は、アクセス許可の案内を出すために知らせる
        guard (try? FileManager.default.contentsOfDirectory(atPath: root)) != nil else {
            return .unreadable
        }

        guard let rootDevice = Self.directoryDevice(root) else { return .unreadable }

        // 1本で順に読むと ~/Sites で30秒ほどかかるので、直下のフォルダごとに並行して探す
        var found: [FoundFolder] = []
        var subtrees: [String] = []
        let children = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        for name in children {
            let path = root == "/" ? "/" + name : root + "/" + name
            // シンボリックリンクと別ボリュームには入らない
            guard Self.directoryDevice(path) == rootDevice else { continue }
            if targetNames.contains(name) {
                found.append(FoundFolder(path: path))
            } else if !shouldSkip(name: name, path: path) {
                subtrees.append(path)
            }
        }

        let collected = Mutex<[FoundFolder]>([])
        DispatchQueue.concurrentPerform(iterations: subtrees.count) { [subtrees] index in
            let folders = walk(subtrees[index])
            collected.withLock { $0.append(contentsOf: folders) }
        }
        return .found(found + collected.withLock { $0 })
    }

    /// subtree の中（subtree 自体は確認済み）を find と同じ fts でたどる。
    /// FileManager の列挙はファイルごとに属性を調べるので、さらに数倍遅い
    private func walk(_ subtree: String) -> [FoundFolder] {
        guard let subtreeCString = strdup(subtree) else { return [] }
        defer { free(subtreeCString) }
        var paths: [UnsafeMutablePointer<CChar>?] = [subtreeCString, nil]
        // FTS_PHYSICAL: シンボリックリンクをたどらない / FTS_XDEV: 別ボリュームに入らない
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV | FTS_NOSTAT, nil) else {
            return []
        }
        defer { fts_close(fts) }

        var found: [FoundFolder] = []
        while let entry = fts_read(fts) {
            // 行きがけのフォルダだけを見る（ファイル・リンク・帰りがけ・読めないフォルダは無視）
            guard Int32(entry.pointee.fts_info) == FTS_D, entry.pointee.fts_level > 0 else { continue }
            let path = String(cString: entry.pointee.fts_path)
            let name = (path as NSString).lastPathComponent

            if targetNames.contains(name) {
                found.append(FoundFolder(path: path))
                fts_set(fts, entry, FTS_SKIP)
            } else if shouldSkip(name: name, path: path) {
                fts_set(fts, entry, FTS_SKIP)
            }
        }
        return found
    }

    private func shouldSkip(name: String, path: String) -> Bool {
        name == ".git" || skippedPaths.contains(path) || Self.isPackage(name: name, path: path)
    }

    /// シンボリックリンクでない本物のフォルダなら、そのボリュームの番号を返す
    private static func directoryDevice(_ path: String) -> dev_t? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return info.st_dev
    }

    /// .app などのパッケージか。問い合わせは重いので、拡張子のある名前のときだけ調べる
    private static func isPackage(name: String, path: String) -> Bool {
        guard !name.hasPrefix("."), !(name as NSString).pathExtension.isEmpty else { return false }
        let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey])
        return values?.isPackage ?? false
    }
}

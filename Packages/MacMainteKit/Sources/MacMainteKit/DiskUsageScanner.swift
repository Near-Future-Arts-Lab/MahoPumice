import Darwin
import Foundation

public struct DiskScanProgress: Sendable {
    public let itemCount: Int
    public let bytes: Int64
    public let directory: String
}

/// 物理ブロック数を一度の走査で積み上げる。除外設定には触れない。
public struct DiskUsageScanner: Sendable {
    private let home: String
    private let minimumCandidateBytes: Int64

    public init(home: String = NSHomeDirectory(), minimumCandidateBytes: Int64 = 50 * 1024 * 1024) {
        self.home = URL(fileURLWithPath: home, isDirectory: true).standardizedFileURL.path
        self.minimumCandidateBytes = minimumCandidateBytes
    }

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private struct Directory {
        let path: String
        let kind: CleanupKind?
        let covered: Bool
        let skippedAtStart: Int
        var bytes: Int64
        var children: [DiskFolder] = []

        // 各階層で大きなものだけを残す。小さいものも親の合計には含まれる。
        mutating func append(_ folder: DiskFolder) {
            children.append(folder)
            if children.count > 80 { children = Array(children.sorted(by: larger).prefix(40)) }
        }

        func larger(_ lhs: DiskFolder, _ rhs: DiskFolder) -> Bool {
            lhs.bytes == rhs.bytes ? lhs.path < rhs.path : lhs.bytes > rhs.bytes
        }

        func folder() -> DiskFolder {
            DiskFolder(path: path, bytes: bytes, category: .other,
                       children: Array(children.sorted(by: larger).prefix(40)))
        }
    }

    public func scan(
        root: URL, tracking: Set<String> = [], progress: @Sendable (DiskScanProgress) -> Void = { _ in }
    ) throws -> DiskReport {
        let start = Date()
        let rootPath = root.standardizedFileURL.path
        var info = stat()
        guard lstat(rootPath, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard let name = strdup(rootPath) else { throw POSIXError(.ENOMEM) }
        defer { free(name) }
        var paths: [UnsafeMutablePointer<CChar>?] = [name, nil]
        guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { fts_close(stream) }

        var stack: [Directory] = []
        var rootNode: DiskFolder?
        var links = Set<FileID>()
        var candidates: [DiskCandidate] = []
        var trackedSizes: [String: Int64] = [:]
        var skipped = 0
        var itemCount = 0
        var total: Int64 = 0
        var nextUpdate = ContinuousClock.now

        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = fts_read(stream) else {
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                break
            }
            let item = entry.pointee
            let level = Int(item.fts_level)
            let type = Int32(item.fts_info)
            if type == FTS_DNR || type == FTS_ERR || type == FTS_NS || type == FTS_DC {
                if level == 0 { throw CocoaError(.fileReadNoPermission) }
                skipped += 1
                // DNR はディレクトリに入った後、DP の代わりに届く場合がある。
                if stack.count > level {
                    let incomplete = stack.removeLast()
                    stack[stack.count - 1].bytes += incomplete.bytes
                }
                continue
            }
            if type == FTS_DP {
                guard stack.count == level + 1 else { continue }
                let directory = stack.removeLast()
                if tracking.contains(directory.path) { trackedSizes[directory.path] = directory.bytes }
                if let kind = directory.kind, directory.bytes > 0 {
                    var candidate = DiskCandidate(path: directory.path, kind: kind, bytes: directory.bytes)
                    if level > 0, directory.skippedAtStart == skipped, let original = item.fts_statp?.pointee {
                        candidate.identity = ArtifactIdentity(path: directory.path, kind: kind, attributes: original)
                    }
                    candidates.append(candidate)
                }
                if level == 0 {
                    rootNode = directory.folder()
                } else {
                    stack[level - 1].bytes += directory.bytes
                    if level <= 5 && directory.bytes > 0 {
                        stack[level - 1].append(directory.folder())
                    }
                }
                continue
            }
            guard let attributes = item.fts_statp?.pointee, attributes.st_dev == info.st_dev else { continue }
            itemCount += 1
            if itemCount % 512 == 1, ContinuousClock.now >= nextUpdate {
                progress(.init(itemCount: itemCount, bytes: total, directory: stack.last?.path ?? rootPath))
                nextUpdate = .now.advanced(by: .milliseconds(300))
            }
            if type != FTS_D, attributes.st_nlink > 1,
               !links.insert(FileID(device: attributes.st_dev, inode: attributes.st_ino)).inserted { continue }
            let bytes = Int64(attributes.st_blocks) * 512
            total += bytes
            if type == FTS_D {
                let path = String(cString: item.fts_path)
                let covered = stack.last?.covered ?? false
                let kind = covered ? nil : DiskRules.match(path, home: home, depth: level)
                stack.append(Directory(path: path, kind: kind, covered: covered || kind != nil,
                                       skippedAtStart: skipped, bytes: bytes))
            } else if level > 0 {
                stack[level - 1].bytes += bytes
            }
        }

        guard let rootNode else { throw CocoaError(.fileReadUnknown) }
        let totals = candidates.reduce(into: [CleanupKind: Int64]()) { $0[$1.kind, default: 0] += $1.bytes }
        let minimum = max(1, rootNode.bytes / 4000)
        let tree = try classify(rootNode, inherited: nil, minimum: minimum)
        return DiskReport(
            root: tree, space: VolumeSpace(at: root), scannedAt: Date(), elapsed: -start.timeIntervalSinceNow,
            skippedCount: skipped, candidates: candidates.filter { totals[$0.kind, default: 0] >= minimumCandidateBytes }
                .sorted { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes },
            trackedSizes: trackedSizes
        )
    }

    private func classify(_ node: DiskFolder, inherited: DiskCategory?, minimum: Int64) throws -> DiskFolder {
        try Task.checkCancellation()
        var category = DiskCategory.classify(path: node.path, homePath: home, inherited: inherited)
        if category == .documents || category == .other {
            let markers = [".git", "package.json", "pyproject.toml", "Cargo.toml", "go.mod"]
            if markers.contains(where: { FileManager.default.fileExists(atPath: node.path + "/" + $0) }) {
                category = .code
            }
        }
        let children = try node.children.filter { $0.bytes >= minimum }.map {
            try classify($0, inherited: category, minimum: minimum)
        }
        return DiskFolder(path: node.path, bytes: node.bytes, category: category, children: children)
    }
}

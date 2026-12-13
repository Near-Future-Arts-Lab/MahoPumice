import Foundation

public struct VolumeSpace: Codable, Sendable {
    public let total: Int64
    public let free: Int64

    public init?(at url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity else { return nil }
        self.total = Int64(total)
        self.free = Int64(free)
    }
}

public struct DiskReport: Codable, Sendable {
    public let root: DiskFolder
    public let space: VolumeSpace?
    public let scannedAt: Date
    public let elapsed: TimeInterval
    public let skippedCount: Int
    public let candidates: [DiskCandidate]
    /// ツリーマップから省いた除外対象も、追加の走査なしで参照できるようにする。
    public let trackedSizes: [String: Int64]

    public var folderSizes: [String: Int64] {
        var result = trackedSizes
        for candidate in candidates { result[candidate.path] = candidate.bytes }
        func collect(_ folder: DiskFolder) {
            result[folder.path] = folder.bytes
            folder.children.forEach(collect)
        }
        collect(root)
        return result
    }
}

extension DiskReport {
    /// ゴミ箱に移動したフォルダを結果から外し、上の階層の容量から差し引く。
    /// 長時間かかる再スキャンをせずに、移動後も結果を使い続けるためのもの。
    public func removing(_ paths: Set<String>) -> DiskReport {
        func isInside(_ path: String, _ parent: String) -> Bool { path == parent || path.hasPrefix(parent + "/") }
        // 入れ子で選ばれていても二重に差し引かないよう、いちばん外側だけを数える。
        let removed = candidates.filter { item in
            paths.contains(item.path) && !paths.contains { $0 != item.path && isInside(item.path, $0) }
        }
        func isRemoved(_ path: String) -> Bool { removed.contains { isInside(path, $0.path) } }
        func freed(under path: String) -> Int64 {
            removed.filter { isInside($0.path, path) }.reduce(0) { $0 + $1.bytes }
        }
        func prune(_ folder: DiskFolder) -> DiskFolder {
            DiskFolder(path: folder.path, bytes: folder.bytes - freed(under: folder.path), category: folder.category,
                       children: folder.children.filter { !isRemoved($0.path) }.map(prune))
        }
        var sizes = trackedSizes.filter { !isRemoved($0.key) }
        for (path, bytes) in sizes { sizes[path] = bytes - freed(under: path) }
        return DiskReport(
            root: prune(root), space: space, scannedAt: scannedAt, elapsed: elapsed, skippedCount: skippedCount,
            candidates: candidates.filter { !isRemoved($0.path) }, trackedSizes: sizes
        )
    }
}

public struct DiskFolder: Codable, Identifiable, Sendable {
    public let path: String
    public let bytes: Int64
    public let category: DiskCategory
    public let children: [DiskFolder]

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var otherBytes: Int64 { bytes - children.reduce(0) { $0 + $1.bytes } }
}

public struct DiskCandidate: Codable, Identifiable, Sendable {
    public let path: String
    public let kind: CleanupKind
    public let bytes: Int64
    public var id: String { path }
    // 移動に必要な情報は今回の走査中だけ保持し、保存したレポートには含めない。
    var identity: ArtifactIdentity?
    enum CodingKeys: CodingKey { case path, kind, bytes }
    public var canMoveToTrash: Bool { identity != nil }
}

public enum DiskCategory: String, Codable, CaseIterable, Sendable {
    case documents = "書類・メディア"
    case code = "プロジェクト"
    case tools = "開発ツール"
    case cache = "キャッシュ"
    case sdk = "SDK"
    case models = "AI モデル"
    case apps = "アプリのデータ"
    case other = "その他"

    static func classify(path: String, homePath: String, inherited: DiskCategory?) -> Self {
        if inherited == .code { return .code }
        let name = (path as NSString).lastPathComponent
        if ["node_modules", ".next", ".turbo"].contains(name) { return .code }
        let relative = DiskRules.relative(path, to: homePath) ?? ""
        for (category, prefixes) in groups {
            if prefixes.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) {
                return category
            }
        }
        if relative.hasPrefix(".") { return .tools }
        return .other
    }

    private static let groups: [(DiskCategory, [String])] = [
        (.models, [".ollama", ".cache/huggingface", ".lmstudio"]),
        (.sdk, ["Library/Developer", "Library/Android", ".android"]),
        (.cache, [".npm", ".pnpm-store", "Library/pnpm", ".gradle", ".cargo", "go", ".bun",
                  ".cache", "Library/Caches", ".m2", ".nuget"]),
        (.documents, ["Desktop", "Documents", "Pictures", "Movies", "Music", "Downloads"]),
        (.apps, ["Library"]),
    ]
}

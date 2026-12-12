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

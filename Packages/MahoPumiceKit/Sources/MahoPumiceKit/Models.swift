import Foundation

/// 除外の記録がどうやってできたか
public enum ExclusionKind: String, Codable, Sendable, CaseIterable {
    /// 探索で見つけてアプリが除外した
    case auto
    /// 一覧から手動で追加した
    case manual
    /// 見つけた時点ですでに Time Machine から除外されていた
    case existing
}

/// 除外したフォルダ1件分の記録
public struct ExclusionRecord: Codable, Equatable, Identifiable, Sendable {
    public var path: String
    public var kind: ExclusionKind
    /// 除外した日時（既存のものは見つけた日時）
    public var excludedAt: Date

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }

    /// `.` で始まるフォルダは Spotlight がもともと登録しないので、Spotlight の除外リストには入れない
    public var isSpotlightTarget: Bool { !name.hasPrefix(".") }

    public init(path: String, kind: ExclusionKind, excludedAt: Date) {
        self.path = path
        self.kind = kind
        self.excludedAt = excludedAt
    }
}

/// 利用者が解除したので、自動では除外しないフォルダ
public struct IgnoredFolder: Codable, Equatable, Identifiable, Sendable {
    public var path: String
    public var ignoredAt: Date

    public var id: String { path }

    public init(path: String, ignoredAt: Date) {
        self.path = path
        self.ignoredAt = ignoredAt
    }
}

/// 探索で見つかった、除外名に一致するフォルダ
public struct FoundFolder: Equatable, Sendable {
    public var path: String
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String) {
        self.path = path
    }
}

public struct ScanResult: Equatable, Sendable {
    public var found: [FoundFolder]
    /// 存在するのに読めなかった探す場所（フォルダへのアクセス許可がないなど）
    public var unreadableRoots: [String]

    public init(found: [FoundFolder], unreadableRoots: [String]) {
        self.found = found
        self.unreadableRoots = unreadableRoots
    }
}

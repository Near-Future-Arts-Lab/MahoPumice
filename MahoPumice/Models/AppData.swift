import Foundation
import MahoPumiceKit

struct AppSettings: Codable, Equatable, Sendable {
    /// 探す場所（絶対パス）
    var searchRoots: [String]
    /// 除外するフォルダ名
    var folderNames: [String]
    var intervalMinutes: Int

    static let intervalChoices = [15, 30, 60, 180, 360, 720, 1440]

    static func defaults(homeDirectory: String) -> AppSettings {
        AppSettings(
            searchRoots: [homeDirectory + "/Sites"],
            folderNames: ["node_modules", ".claude", ".cursor", ".codex", ".gemini", ".grok", ".grokbot"],
            intervalMinutes: 60
        )
    }
}

/// state.json に保存する内容
struct AppData: Codable, Equatable, Sendable {
    var settings: AppSettings
    var records: [ExclusionRecord]
    var ignored: [IgnoredFolder]
    var lastScanAt: Date?
    var lastScanNewCount: Int
    /// 「すべて外す」のあとは、勝手に除外し直さないよう自動実行を止める
    var isPaused: Bool
    /// 登録が失われても、管理中の Spotlight 除外を解除するまでは後始末を完了扱いにしない。
    var hasManagedSpotlightExclusions: Bool?
    /// root の補助プログラムを使う機能のオン/オフ。nil は、この項目がなかった版の state.json で引き継ぎの判定前
    var privilegedFeaturesEnabled: Bool?

    static func initial(homeDirectory: String) -> AppData {
        AppData(
            settings: .defaults(homeDirectory: homeDirectory),
            records: [],
            ignored: [],
            lastScanAt: nil,
            lastScanNewCount: 0,
            isPaused: false,
            privilegedFeaturesEnabled: false
        )
    }
}

enum SpotlightState: Equatable, Sendable {
    /// 利用者が root 権限の必要な機能をオンにしていない（正常な状態）
    case off
    /// 補助プログラムがまだ登録されていない
    case notRegistered
    /// システム設定の「ログイン項目」で許可待ち
    case requiresApproval
    /// MahoPumice にフルディスクアクセスがなく、補助プログラムが設定ファイルを読めない
    case needsFullDiskAccess
    case active(managedCount: Int)
    case failed(String)

    var syncFailure: String? {
        switch self {
        case .off, .active: nil
        case .failed(let message): "Spotlight: \(message)"
        default: summary
        }
    }

    var summary: String {
        switch self {
        case .off: "Spotlight: オフ"
        case .notRegistered: "Spotlight: 未設定"
        case .requiresApproval: "Spotlight: 許可待ち"
        case .needsFullDiskAccess: "Spotlight: フルディスクアクセスが必要"
        case .active(let count): "Spotlight: 有効（\(count) 件を除外中）"
        case .failed: "Spotlight: エラー"
        }
    }
}

/// システム設定などで入れた除外1件（このアプリが付けたものは含まない）
struct SystemExclusionEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case spotlight
        case timeMachine

        var label: String {
            switch self {
            case .spotlight: "Spotlight"
            case .timeMachine: "Time Machine"
            }
        }
    }

    var kind: Kind
    var path: String
    /// その場所にファイルやフォルダがあるか（ないものは除外が効いていない）
    var exists: Bool

    var id: String { Self.id(kind: kind, path: path) }

    /// 同じパスが Spotlight と Time Machine の両方にあっても区別できるよう、種類も含める
    static func id(kind: Kind, path: String) -> String { "\(kind.rawValue):\(path)" }
    var kindLabel: String { kind.label }
    var existenceLabel: String { exists ? "" : "見つかりません" }

    static func entries(from exclusions: SystemExclusions) -> [SystemExclusionEntry] {
        let fileManager = FileManager.default
        let spotlight = exclusions.spotlight.map { SystemExclusionEntry(kind: .spotlight, path: $0, exists: fileManager.fileExists(atPath: $0)) }
        let timeMachine = exclusions.timeMachine.map { SystemExclusionEntry(kind: .timeMachine, path: $0, exists: fileManager.fileExists(atPath: $0)) }
        return spotlight + timeMachine
    }
}

/// 常駐プロセスの負荷の測定結果
enum ProcessLoadState: Equatable, Sendable {
    /// 比べる相手になる1回目の測定しかまだない
    case measuring
    /// latest は直近の測定の間の負荷。sustained はしきい値以上が続いているもの
    case measured(latest: LoadInterval, sustained: [SustainedLoad])
    case failed(String)
}

extension ExclusionKind {
    var label: String {
        switch self {
        case .auto: "自動"
        case .manual: "手動"
        case .existing: "既存"
        }
    }
}

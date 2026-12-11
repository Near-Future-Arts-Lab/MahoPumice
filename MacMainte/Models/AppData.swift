import Foundation
import MacMainteKit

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

    static func initial(homeDirectory: String) -> AppData {
        AppData(
            settings: .defaults(homeDirectory: homeDirectory),
            records: [],
            ignored: [],
            lastScanAt: nil,
            lastScanNewCount: 0,
            isPaused: false
        )
    }
}

enum SpotlightState: Equatable, Sendable {
    /// 補助プログラムがまだ登録されていない
    case notRegistered
    /// システム設定の「ログイン項目」で許可待ち
    case requiresApproval
    /// MacMainte にフルディスクアクセスがなく、補助プログラムが設定ファイルを読めない
    case needsFullDiskAccess
    case active(managedCount: Int)
    case failed(String)

    var summary: String {
        switch self {
        case .notRegistered: "Spotlight: 未設定"
        case .requiresApproval: "Spotlight: 許可待ち"
        case .needsFullDiskAccess: "Spotlight: フルディスクアクセスが必要"
        case .active(let count): "Spotlight: 有効（\(count) 件を除外中）"
        case .failed: "Spotlight: エラー"
        }
    }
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

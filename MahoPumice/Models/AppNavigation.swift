import Observation

enum AppPage: String, CaseIterable {
    case overview = "概要"
    case memory = "メモリ"
    case disk = "ディスク"
    case residents = "常駐アプリ"
    case logs = "診断ログ"
    case development = "開発環境"
    case finish = "一括終了"
    case exclusions = "バックアップと検索"
    case settings = "設定"

    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .residents: "waveform.path.ecg"
        case .logs: "doc.text"
        case .development: "terminal"
        case .finish: "checkmark.circle"
        case .exclusions: "clock.arrow.circlepath"
        case .settings: "slider.horizontal.3"
        }
    }
}

enum SettingsTab { case general, notifications, permissions }
enum ExclusionTab { case records, rules }

/// メニューとウインドウで同じ選択状態を使う。監視処理の寿命には関与しない。
@MainActor
@Observable
final class AppNavigation {
    private(set) var page: AppPage
    var settingsTab = SettingsTab.general
    var exclusionTab = ExclusionTab.records
    var exclusionFilter = ""
    var systemExclusions = false

    init(page: AppPage = .overview) {
        self.page = page
    }

    func show(_ destination: AppPage) {
        page = destination
    }

    func showSettings(_ tab: SettingsTab) {
        settingsTab = tab
        show(.settings)
    }
}

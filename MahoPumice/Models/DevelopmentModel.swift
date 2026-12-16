import CryptoKit
import Foundation
import Observation

struct DevelopmentItem: Identifiable, Sendable {
    enum Target: Sendable {
        case server(pid: Int32, start: UInt64)
        case container(String)
        case simulator(UUID)
    }

    enum Kind: String, CaseIterable, Sendable {
        case server = "ローカルサーバー"
        case container = "Docker コンテナ"
        case simulator = "シミュレータ"
    }

    let target: Target
    let title: String
    let project: String
    let startedAt: Date
    /// ブラウザで開くための待受ポート（昇順）
    let ports: [UInt16]
    let presetKey: String
    let id: String

    init(target: Target, title: String, project: String, startedAt: Date, ports: [UInt16] = [],
         key: String, instance: String) {
        self.target = target
        self.title = title
        self.project = project
        self.startedAt = startedAt
        self.ports = ports
        // プリセットには作業パスを保存しない。停止確認には同じプロジェクトの再起動も区別する ID を使う。
        presetKey = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        id = "\(presetKey):\(instance)"
    }

    var kind: Kind {
        switch target {
        case .server: .server
        case .container: .container
        case .simulator: .simulator
        }
    }

    /// 待受ポートを localhost の URL にしたもの。HTTPS かどうかは判別できないため http で開く。
    var browserURLs: [URL] {
        ports.compactMap { URL(string: "http://localhost:\($0)") }
    }

    var detail: String {
        let minutes = max(0, Int(Date().timeIntervalSince(startedAt) / 60))
        let uptime = switch minutes {
        case 0: "1分未満"
        case 1..<60: "\(minutes)分"
        case 60..<1440: "\(minutes / 60)時間\(minutes % 60)分"
        default: "\(minutes / 1440)日\(minutes / 60 % 24)時間"
        }
        return [project, "稼働 \(uptime)"].filter { !$0.isEmpty }.joined(separator: "　")
    }
}

@MainActor
@Observable
final class DevelopmentModel {
    private(set) var items: [DevelopmentItem] = []
    private(set) var isBusy = false
    private(set) var warnings: [String] = []

    private(set) var didCheckSimulators = false

    func refresh(includeSimulators: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await reload(includeSimulators: includeSimulators)
    }

    func stop(_ targets: [DevelopmentItem]) async -> [String] {
        guard !isBusy else { return ["開発環境の確認中です。完了後に再実行してください。"] }
        guard !targets.isEmpty else { return [] }
        isBusy = true
        defer { isBusy = false }
        let results = await Task.detached(priority: .userInitiated) {
            DevelopmentService.stop(targets)
        }.value
        await reload(includeSimulators: targets.contains { $0.kind == .simulator })
        return results
    }

    private func reload(includeSimulators: Bool) async {
        (items, warnings) = await Task.detached(priority: .utility) {
            var items: [DevelopmentItem] = []
            var warnings: [String] = []
            // Xcode の更新後などは xcrun がインストール認証を求めるため、自動更新では呼ばない。
            let kinds: [DevelopmentItem.Kind] = includeSimulators ? [.server, .container, .simulator] : [.server, .container]
            for kind in kinds {
                do {
                    items += try DevelopmentService.list(kind).sorted { $0.startedAt < $1.startedAt }
                } catch {
                    warnings.append("\(kind.rawValue)　\(error.localizedDescription)")
                }
            }
            return (items, warnings)
        }.value
        didCheckSimulators = includeSimulators
    }
}

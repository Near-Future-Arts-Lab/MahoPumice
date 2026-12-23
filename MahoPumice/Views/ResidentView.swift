import ServiceManagement
import SwiftUI

struct ResidentView: View {
    let processLoad: ProcessLoadState
    @State private var inventory = ResidentInventory()
    @Environment(DetailState.self) private var detail
    @State private var updating = false
    @State private var updatedAt: Date?

    var body: some View {
        @Bindable var detail = detail
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("常駐プロセスの CPU 負荷") {
                Text(loadDescription)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            Picker("表示", selection: $detail.residentSection) {
                ForEach(ResidentItem.Kind.allCases, id: \.self) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(scope).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let entries = inventory.items.filter { $0.kind == detail.residentSection }
            List(entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
                        Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(entry.status).monospacedDigit().fixedSize()
                }
                .padding(.vertical, 3)
                .textSelection(.enabled)
            }
            .overlay {
                if updatedAt == nil {
                    ProgressView("登録状況を確認中…")
                } else if entries.isEmpty {
                    ContentUnavailableView("確認できた項目はありません", systemImage: "tray")
                }
            }
            HStack {
                if let updatedAt {
                    Text("\(entries.count) 件　\(updatedAt.formatted(date: .omitted, time: .standard)) 更新")
                }
                Spacer()
                if inventory.unreadable > 0 {
                    Label("読み込めなかった設定ファイル・フォルダが \(inventory.unreadable) 件あります。",
                          systemImage: "exclamationmark.triangle")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .toolbar {
            ToolbarItem {
                Button(updating ? "更新中…" : "更新", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .disabled(updating)
                .help("更新")
            }
            // macOS 26 以降は隣り合うボタンが1つの背景にまとめられるため、間を空けて分ける。
            if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
            ToolbarItem {
                Button("ログイン項目を開く", systemImage: "arrow.up.forward.app") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                .help("ログイン項目を開く")
            }
        }
        .task { await refresh() }
    }

    private var scope: String {
        switch detail.residentSection {
        case .login:
            "MahoPumice の起動設定と、読み込み時に起動する LaunchAgent を表示します。他のアプリの「ログイン時に開く」を含む一覧は、システム設定で確認できます。"
        case .background:
            "このアプリの補助プログラム、その他の LaunchAgent と LaunchDaemon の設定です。許可済みでも実行中とは限りません。許可の変更はシステム設定で行えます。"
        case .running:
            "Dock に常時表示されないアプリのうち、更新時に実行を確認できたものです。ここにない処理の実行状況や、自動起動の有無は判断できません。"
        }
    }

    private var loadDescription: String {
        switch processLoad {
        case .measuring:
            return "起動から約5分後に、Spotlight や iCloud などの使用率を表示します。"
        case .failed(let message):
            return "計測できませんでした。\(message)"
        case .measured(let latest, let sustained):
            if !sustained.isEmpty {
                return sustained.prefix(3).map {
                    "\($0.name) \(Int($0.cpuPercent.rounded()))%（\(Int($0.duration / 60))分継続）"
                }.joined(separator: "　")
            }
            let top = latest.loads.prefix(3).map { "\($0.name) \($0.cpuPercent.formatted(.number.precision(.fractionLength(1))))%" }
            return "直近\(Int((latest.duration / 60).rounded()))分　" + (top.isEmpty ? "負荷を検出しませんでした" : top.joined(separator: "　"))
        }
    }

    private func refresh() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        var next = await Task.detached(priority: .utility) { ResidentInventory.registrations() }.value
        next.items += ResidentInventory.running()
        inventory = next
        updatedAt = Date()
    }
}

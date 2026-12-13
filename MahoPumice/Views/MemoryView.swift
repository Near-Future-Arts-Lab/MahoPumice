import SwiftUI

extension Int64 {
    var memorySize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .memory)
    }
}

extension MemoryPressure {
    var color: Color {
        switch self {
        case .unknown: .secondary
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }

    var symbol: String {
        switch self {
        case .unknown: "questionmark.circle"
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }
}

struct MemoryView: View {
    let monitor: MemoryMonitor
    private enum Page { case usage, history, incidents }
    @State private var page = Page.usage
    @State private var metric = MemoryMetric.used
    @State private var confirmingClear = false
    @State private var selectedApp: String?
    @State private var aiOnly = false
    @State private var query = ""
    // 終了した CLI のグループは再計測で一覧から消えるため、結果は詳細パネルの外に保持する。
    @State private var terminationResults: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = monitor.latest {
                summary(snapshot)
                Divider()
            }
            if let error = monitor.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).textSelection(.enabled).padding(8)
            }
            Picker("表示", selection: $page) {
                Text("アプリ別").tag(Page.usage)
                Text("使用量の履歴").tag(Page.history)
                Text("圧迫時の記録").tag(Page.incidents)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize().padding(.vertical, 12)
            Divider()
            if !terminationResults.isEmpty {
                HStack(alignment: .top) {
                    ScrollView {
                        Text(terminationResults.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }.frame(maxHeight: 76)
                    Button("閉じる", systemImage: "xmark.circle") { terminationResults = [] }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
                .font(.callout).padding(10).background(.blue.opacity(0.08))
                Divider()
            }
            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if let latest = monitor.latest {
                    Text("最終計測 \(latest.date.formatted(date: .omitted, time: .standard))")
                }
                Spacer()
                Text("5分ごと・圧迫状態の変化時に計測　履歴はこのMacに7日間保存")
                Button("履歴を消去…") { confirmingClear = true }
                    .disabled(monitor.isBusy || monitor.history.points.isEmpty)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(minWidth: 820, minHeight: 520)
        .toolbar {
            ToolbarItem {
                Button(monitor.isBusy ? "計測中…" : "今すぐ計測", systemImage: "arrow.clockwise") {
                    Task { await monitor.refresh() }
                }
                .labelStyle(.titleAndIcon)
                .disabled(monitor.isBusy)
                .keyboardShortcut("r")
            }
        }
        .confirmationDialog("メモリの履歴をすべて消去しますか？", isPresented: $confirmingClear) {
            Button("履歴を消去", role: .destructive) {
                metric = .used
                Task { await monitor.clear() }
            }
        } message: {
            Text("圧迫時の記録も消去します。現在の計測結果は残り、次の計測から新しい履歴を保存します。")
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .usage:
            if let snapshot = monitor.latest {
                MemoryApplicationsView(snapshot: snapshot, growth: monitor.history.growth,
                                       selection: $selectedApp, aiOnly: $aiOnly, query: $query,
                                       showHistory: { name in
                                           metric = .application(name)
                                           page = .history
                                       },
                                       terminated: { results in
                                           terminationResults = results
                                           Task {
                                               // SIGTERM 後の後片付けを待ってから計測し直す。
                                               try? await Task.sleep(for: .seconds(1))
                                               await monitor.refresh()
                                           }
                                       })
            } else if monitor.isBusy {
                ProgressView("メモリを計測中…")
            } else {
                ContentUnavailableView("測定結果がありません", systemImage: "memorychip",
                                       description: Text("「今すぐ計測」で再試行できます。"))
            }
        case .history:
            MemoryHistoryView(history: monitor.history, latest: monitor.latest, metric: $metric)
        case .incidents:
            MemoryIncidentsView(history: monitor.history)
        }
    }

    private func summary(_ snapshot: MemorySnapshot) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("メモリプレッシャー").font(.caption).foregroundStyle(.secondary)
                Label(snapshot.pressure.label, systemImage: snapshot.pressure.symbol)
                    .font(.title3.bold()).foregroundStyle(snapshot.pressure.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            stat("使用中（概算）", value: snapshot.used)
            stat("物理メモリ", value: snapshot.total)
            stat("圧縮", value: snapshot.compressed)
            stat("スワップ", value: snapshot.swap)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private func stat(_ label: String, value: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value?.memorySize ?? "不明").font(.title3.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MemoryApplicationsView: View {
    let snapshot: MemorySnapshot
    let growth: [MemoryGrowth]
    @Binding var selection: String?
    @Binding var aiOnly: Bool
    @Binding var query: String
    let showHistory: (String) -> Void
    let terminated: ([String]) -> Void

    private var filtered: [MemoryGroup] {
        snapshot.groups.filter { group in
            (!aiOnly || group.isAI) && (query.isEmpty || group.name.localizedCaseInsensitiveContains(query) ||
                group.processes.contains { $0.name.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        let groups = filtered
        let selected = groups.first { $0.name == selection } ?? groups.first
        VStack(spacing: 0) {
            if let first = growth.first {
                HStack {
                    Label("\(first.name) が \(first.since.formatted(date: .abbreviated, time: .shortened)) から \(first.increase.memorySize) 増加",
                          systemImage: "chart.line.uptrend.xyaxis")
                        .lineLimit(1)
                    Spacer()
                    Button("推移を見る") { showHistory(first.name) }
                }
                .padding(10).background(.orange.opacity(0.1))
            }
            HSplitView {
                VStack(spacing: 0) {
                    HStack {
                        TextField("アプリ・プロセスを検索", text: $query)
                            .textFieldStyle(.roundedBorder)
                        Toggle("AIツールのみ", isOn: $aiOnly).toggleStyle(.checkbox)
                    }.padding(12)
                    Divider()
                    List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
                        ForEach(groups) { group in
                            HStack(spacing: 10) {
                                Image(systemName: group.isAI ? "sparkles" : "app")
                                    .foregroundStyle(.secondary).frame(width: 18)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.name).lineLimit(1).truncationMode(.middle)
                                    Text("\(group.processes.count) プロセス").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if growth.contains(where: { $0.name == group.name }) {
                                    Image(systemName: "chart.line.uptrend.xyaxis").help("使用量が増加傾向です")
                                }
                                Text(group.bytes.memorySize).monospacedDigit()
                            }
                            .padding(.vertical, 4).tag(group.id)
                        }
                    }
                    .listStyle(.inset)
                }
                .frame(minWidth: 330, idealWidth: 400, maxWidth: 530)
                if let selected {
                    MemoryDetailView(group: selected, showHistory: showHistory, terminated: terminated)
                        .id(selected.id)
                } else {
                    ContentUnavailableView("該当する項目がありません", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

private struct MemoryDetailView: View {
    let group: MemoryGroup
    let showHistory: (String) -> Void
    let terminated: ([String]) -> Void
    @State private var command: String?
    @State private var pending: [MemoryGroup] = []
    @State private var directories: [Int32: String] = [:]

    var body: some View {
        let branches = group.isAI ? group.commandGroups : []
        let selected = branches.first { $0.name == command }
        let processes = selected?.processes ?? group.processes
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.name).font(.title3.bold()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Text("\(group.bytes.memorySize)　\(group.processes.count) プロセス").foregroundStyle(.secondary)
                }
                Spacer()
                Button("履歴を見る") { showHistory(group.name) }
            }
            if group.isAI {
                if !branches.isEmpty {
                    HStack {
                        Picker("実行単位", selection: Binding(get: { selected?.id }, set: { command = $0 })) {
                            Text("すべてのプロセス").tag(String?.none)
                            ForEach(branches) { branch in
                                Text("\(branch.name)　\(branch.bytes.memorySize)").tag(Optional(branch.id))
                            }
                        }
                        let targets = (selected.map { [$0] } ?? branches).filter { $0.root?.start != nil }
                        Button(selected == nil ? "CLI をすべて終了…" : "この CLI を終了…") {
                            directories = Dictionary(uniqueKeysWithValues: targets.compactMap { target in
                                target.root.flatMap { root in CommandTerminator.workingDirectory(root.id).map { (root.id, $0) } }
                            })
                            pending = targets
                        }
                        .disabled(targets.isEmpty)
                    }
                }
                let node = processes.filter { $0.name == "node" }.count
                let mcp = processes.filter { $0.name.localizedCaseInsensitiveContains("mcp") }.count
                Text("CLI \(selected == nil ? branches.count : 1)　 Node.js \(node)　 MCP 関連 \(mcp)")
                    .font(.headline).monospacedDigit()
                Text("実行名から判別したプロセス数です。会話数やサーバー数とは異なります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Table(processes) {
                TableColumn("プロセス", value: \.name)
                TableColumn("PID") { item in Text(String(item.id)).foregroundStyle(.secondary) }
                    .width(60)
                TableColumn("メモリ") { item in
                    Text(item.bytes.memorySize).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }.width(85)
            }
            Text("起動元をたどって関連プロセスを合算した概算です。共有・圧縮分などにより、合計は物理メモリと一致しません。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } })) {
            confirmation
        }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(pending.count) 個の CLI を終了しますか？").font(.headline)
            Text("作業中の会話や処理は中断されます。配下の MCP サーバーなども CLI と一緒に終了するのが通常です。計測後に入れ替わったプロセスには送りません。")
                .fixedSize(horizontal: false, vertical: true)
            List(pending) { target in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(target.name)　\(target.bytes.memorySize)").fontWeight(.medium).monospacedDigit()
                    Text(target.root.flatMap { directories[$0.id] } ?? "作業フォルダ不明")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                .padding(.vertical, 3)
            }
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { pending = [] }
                    .keyboardShortcut(.cancelAction)
                Button("終了を要求", role: .destructive) {
                    let results = CommandTerminator.terminate(pending.compactMap(\.root))
                    pending = []
                    command = nil
                    terminated(results)
                }
            }
        }
        .padding(20)
        .frame(width: 570, height: 380)
    }
}

import SwiftUI

struct DevelopmentView: View {
    let model: DevelopmentModel
    @State private var selection = Set<String>()
    @State private var pending: [DevelopmentItem] = []
    @State private var confirming = false
    @Environment(DetailState.self) private var detail
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("種類ごとに稼働時間の長い順で表示します。使っていないことを確認して、停止するものを選んでください。")
                .foregroundStyle(.secondary)
            SimulatorCheckRow(model: model)
            if model.items.isEmpty {
                ContentUnavailableView(model.isBusy ? "開発環境を確認中…" : "停止候補がありません",
                                       systemImage: "terminal")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(DevelopmentItem.Kind.allCases, id: \.self) { kind in
                        let items = model.items.filter { $0.kind == kind }
                        if !items.isEmpty {
                            Section(kind.rawValue) {
                                ForEach(items) { item in
                                    HStack {
                                        Toggle(isOn: selected(item)) { row(item) }
                                            .toggleStyle(.checkbox)
                                        Spacer()
                                        // チェックボックスのラベル内に置くと選択も切り替わるため、外に並べる
                                        links(item)
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .disabled(model.isBusy)
            }
            ForEach(model.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            if !detail.developmentResults.isEmpty {
                HStack(alignment: .top) {
                    ScrollView {
                        Text(detail.developmentResults.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }.frame(maxHeight: 76)
                    Button("閉じる", systemImage: "xmark.circle") { detail.developmentResults = [] }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            Divider()
            HStack {
                Text("自動確認の対象は開発用ランタイムの TCP 待受とローカル Docker です。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("選択した \(selection.count) 件を停止…") {
                    pending = model.items.filter { selection.contains($0.id) }
                    confirming = !pending.isEmpty
                }
                .disabled(selection.isEmpty || model.isBusy)
            }
        }
        .padding(20)
        .toolbar {
            ToolbarItemGroup {
                Button(model.isBusy ? "確認中…" : "更新", systemImage: "arrow.clockwise") {
                    Task { await model.refresh() }
                }
                .disabled(model.isBusy)
                .help("更新")
            }
        }
        .task { await model.refresh() }
        .onChange(of: model.items.map(\.id)) { _, ids in selection.formIntersection(ids) }
        .sheet(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(pending.count) 件の開発環境を停止しますか？").font(.headline)
                Text("接続中の処理や保存していない作業が失われることがあります。再起動した対象は停止しません。")
                    .fixedSize(horizontal: false, vertical: true)
                List(pending) { item in row(item) }
                HStack {
                    Spacer()
                    Button("キャンセル", role: .cancel) { confirming = false }
                        .keyboardShortcut(.cancelAction)
                    Button("停止を要求", role: .destructive) {
                        let targets = pending
                        confirming = false
                        selection.removeAll()
                        detail.developmentResults = []
                        Task { detail.developmentResults = await model.stop(targets) }
                    }
                    .disabled(model.isBusy)
                }
            }
            .padding(20)
            .frame(width: 570, height: 360)
        }
    }

    private func selected(_ item: DevelopmentItem) -> Binding<Bool> {
        Binding(get: { selection.contains(item.id) }, set: { enabled in
            if enabled { selection.insert(item.id) } else { selection.remove(item.id) }
        })
    }

    private func links(_ item: DevelopmentItem) -> some View {
        HStack(spacing: 6) {
            ForEach(item.browserURLs, id: \.self) { url in
                Button(":\(url.port ?? 0)", systemImage: "safari") { openURL(url) }
                    .controlSize(.small)
                    .help("\(url.absoluteString) をブラウザで開く")
            }
        }
    }

    private func row(_ item: DevelopmentItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).fontWeight(.medium).monospacedDigit()
            Text(item.detail).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .help(item.startedAt.formatted(date: .abbreviated, time: .standard) + " に起動")
    }
}

struct SimulatorCheckRow: View {
    let model: DevelopmentModel

    var body: some View {
        HStack {
            Button("シミュレータも確認", systemImage: "iphone") {
                Task { await model.refresh(includeSimulators: true) }
            }
            .buttonStyle(.bordered)
            .disabled(model.isBusy)
            Text(model.didCheckSimulators ? "起動中のシミュレータも確認対象に含めました。" : "Xcode の設定によっては認証を求められます。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

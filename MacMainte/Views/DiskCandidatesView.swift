import MacMainteKit
import SwiftUI

extension CleanupKind {
    var title: String {
        switch self {
        case .appCaches: "アプリのキャッシュ"
        case .logs: "ユーザーログ"
        case .npm: "npm キャッシュ"
        case .pnpm: "pnpm ストア"
        case .bun: "Bun キャッシュ"
        case .gradle: "Gradle キャッシュ"
        case .cargo: "Cargo レジストリ"
        case .goModules: "Go モジュール"
        case .derivedData: "Xcode DerivedData"
        case .deviceSupport: "iOS DeviceSupport"
        case .simulatorCache: "シミュレータのキャッシュ"
        case .toolCache: "ツールキャッシュ"
        case .next: "Next.js ビルドキャッシュ"
        case .turbo: "Turborepo キャッシュ"
        case .rustTarget: "Rust ビルド成果物"
        case .modules: "node_modules"
        case .simulators: "iOS シミュレータ"
        case .archives: "Xcode Archives"
        case .android: "Android SDK"
        case .avd: "Android 仮想デバイス"
        case .docker: "Docker のデータ"
        case .ollama: "Ollama モデル"
        case .huggingFace: "Hugging Face キャッシュ"
        case .lmStudio: "LM Studio モデル"
        case .trash: "ゴミ箱"
        case .downloads: "ダウンロード"
        }
    }

    var note: String {
        switch self {
        case .modules, .pnpm: "共有ファイルがあると、実際に空く容量は少なくなります。"
        case .archives: "配布済みアプリのクラッシュ解析に必要なファイルが含まれます。"
        case .docker: "コンテナやボリュームを含みます。Docker 側で使用状況を確認してください。"
        case .simulators, .avd, .android: "開発ツールで使用中の端末や SDK を確認してください。"
        case .ollama, .huggingFace, .lmStudio: "モデルの再取得には時間がかかります。"
        case .trash, .downloads: "必要なファイルが残っていないか Finder で確認してください。"
        case .logs: "障害調査に必要なログは残してください。"
        default: "使用中のアプリやビルドを確認してください。次回の起動やビルドに時間がかかる場合があります。"
        }
    }
}

struct DiskCandidatesView: View {
    let report: DiskReport
    @Binding var selected: Set<String>
    let reveal: (String) -> Void

    private struct Group: Identifiable {
        let id: CleanupKind
        let items: [DiskCandidate]
        let bytes: Int64
    }

    private var candidateGroups: [Group] {
        let byKind = Dictionary(grouping: report.candidates, by: \.kind)
        let groups = byKind.map { kind, items in
            Group(id: kind, items: items, bytes: items.reduce(Int64(0)) { $0 + $1.bytes })
        }
        return groups.sorted { a, b in
            if a.bytes == b.bytes { return a.id.rawValue < b.id.rawValue }
            return a.bytes > b.bytes
        }
    }

    var body: some View {
        let groups = candidateGroups
        VStack(alignment: .leading, spacing: 0) {
            Text("整理候補").font(.headline).padding()
            if groups.isEmpty {
                ContentUnavailableView("候補はありません", systemImage: "checkmark.circle",
                                       description: Text("種類ごとの合計が 50 MB 以上の候補を表示します。"))
            } else {
                List {
                    ForEach([false, true], id: \.self) { review in
                        let matching = groups.filter { $0.id.needsReview == review }
                        if !matching.isEmpty {
                            Section {
                                ForEach(matching) { group in
                                    DisclosureGroup {
                                        Text(group.id.note).font(.caption).foregroundStyle(.secondary)
                                        ForEach(group.items) { item in candidate(item) }
                                    } label: {
                                        HStack {
                                            Text(group.id.title)
                                            if group.items.count > 1 { Text("× \(group.items.count)").foregroundStyle(.secondary) }
                                            Spacer()
                                            Text(group.bytes.diskSize).monospacedDigit()
                                        }
                                    }
                                }
                            } header: {
                                Label(review ? "要確認" : "再生成できる候補", systemImage: "circle.fill")
                                    .foregroundStyle(review ? .orange : .green)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                Divider()
                selectionSummary
            }
        }
    }

    private func candidate(_ item: DiskCandidate) -> some View {
        HStack {
            Toggle("見積もりに含める", isOn: Binding(
                get: { selected.contains(item.path) },
                set: { if $0 { selected.insert(item.path) } else { selected.remove(item.path) } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            Button { reveal(item.path) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.path.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                    Text(item.bytes.diskSize).font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("\(item.path)\nツリーマップで近くの階層を表示")
            Spacer()
            Button("Finder") { revealInFinder(item.path) }
        }
    }

    private var selectionSummary: some View {
        let bytes = report.candidates.filter { selected.contains($0.path) }.reduce(0) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("選択中 \(selected.count) 件").font(.headline)
                Spacer()
                Text(bytes.diskSize).monospacedDigit()
                Button("選択解除") { selected.removeAll() }.disabled(selected.isEmpty)
            }
            if let space = report.space {
                LabeledContent("整理後の空き容量の目安", value: min(space.total, space.free + bytes).diskSize)
            }
            Text("選択だけでは削除されません。共有ファイルなどにより実際に空く容量は異なります。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

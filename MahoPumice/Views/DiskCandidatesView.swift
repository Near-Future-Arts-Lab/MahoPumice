import AppKit
import MahoPumiceKit
import SwiftUI

extension CleanupKind {
    var molePreview: String? {
        switch self {
        case .modules, .next, .turbo, .rustTarget: "mo purge --dry-run"
        case .downloads: "mo installer --dry-run"
        default: needsReview ? nil : "mo clean --dry-run"
        }
    }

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
    let model: AppModel
    let report: DiskReport
    @Binding var selected: Set<String>
    let reveal: (String) -> Void
    @State private var confirming = false
    @State private var copied: CleanupKind?
    @Environment(DetailState.self) private var detail

    private struct Group: Identifiable {
        let id: CleanupKind
        let items: [DiskCandidate]
        let bytes: Int64
    }

    private var matches: [DiskCandidate] {
        guard !detail.candidateQuery.isEmpty else { return report.candidates }
        return report.candidates.filter {
            $0.path.abbreviatedPath.localizedCaseInsensitiveContains(detail.candidateQuery)
                || $0.path.localizedCaseInsensitiveContains(detail.candidateQuery)
                || $0.kind.title.localizedCaseInsensitiveContains(detail.candidateQuery)
        }
    }

    private func candidateGroups(_ items: [DiskCandidate]) -> [Group] {
        let byKind = Dictionary(grouping: items, by: \.kind)
        let groups = byKind.map { kind, items in
            Group(id: kind, items: items, bytes: items.reduce(Int64(0)) { $0 + $1.bytes })
        }
        return groups.sorted { a, b in
            if a.bytes == b.bytes { return a.id.rawValue < b.id.rawValue }
            return a.bytes > b.bytes
        }
    }

    var body: some View {
        @Bindable var detail = detail
        let items = matches
        let selection = items.filter { selected.contains($0.path) }
        let excluded = Set(model.data.records.map(\.path))
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("整理候補 \(items.count) 件").font(.headline).fixedSize()
                Spacer()
                TextField("候補名・パスで検索", text: $detail.candidateQuery)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: detail.candidateQuery) {
                        // 絞り込みで見えなくなった候補を移動しない。
                        selected.formIntersection(items.map(\.path))
                    }
                if !detail.candidateQuery.isEmpty {
                    Button("検索をクリア", systemImage: "xmark.circle.fill") { detail.candidateQuery = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            .padding()
            if report.candidates.isEmpty {
                ContentUnavailableView("候補はありません", systemImage: "checkmark.circle",
                                       description: Text("種類ごとの合計が 50 MB 以上の候補を表示します。"))
            } else if items.isEmpty {
                ContentUnavailableView.search(text: detail.candidateQuery)
            } else {
                if detail.candidateQuery.isEmpty {
                    groupedList(candidateGroups(items), excluded: excluded)
                } else {
                    List(items) { item in
                        candidate(item, excluded: excluded.contains(item.path))
                    }
                    .listStyle(.inset)
                }
                Divider()
                selectionSummary(selection)
            }
        }
        .sheet(isPresented: $confirming) {
            ArtifactTrashSheet(items: selection, busy: model.isScanning || model.isCleaningUp) {
                let paths = Set(selection.map(\.path))
                confirming = false
                Task { await model.disk.moveToTrash(paths, scannedAt: report.scannedAt) }
            }
        }
    }

    private func groupedList(_ groups: [Group], excluded: Set<String>) -> some View {
        List {
            ForEach([false, true], id: \.self) { review in
                let matching = groups.filter { $0.id.needsReview == review }
                if !matching.isEmpty {
                    Section {
                        ForEach(matching) { group in
                            DisclosureGroup {
                                Text(group.id.note).font(.caption).foregroundStyle(.secondary)
                                if let preview = group.id.molePreview {
                                    moleButton(group.id, command: preview)
                                }
                                ForEach(group.items) { item in candidate(item, excluded: excluded.contains(item.path)) }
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
    }

    private func moleButton(_ kind: CleanupKind, command: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(command, forType: .string) { copied = kind }
        } label: {
            Label(copied == kind ? "コピー済み　\(command)" : "\(command) をコピー",
                  systemImage: copied == kind ? "checkmark" : "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.link)
        .help("Mole の確認用コマンドです。対象はこの選択に限定されません。アプリからは実行しません。")
    }

    private func candidate(_ item: DiskCandidate, excluded: Bool) -> some View {
        HStack {
            Toggle("整理候補を選択", isOn: Binding(
                get: { selected.contains(item.path) },
                set: { if $0 { selected.insert(item.path) } else { selected.remove(item.path) } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            Button { reveal(item.path) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.path.abbreviatedPath).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(item.bytes.diskSize)
                        if !detail.candidateQuery.isEmpty { Text(item.kind.title).lineLimit(1) }
                        if isMovable(item) {
                            Text("移動可")
                                .help(model.disk.isRestored ? "移動の直前にフォルダを確認し、変わっていたものは移動しません。" : "")
                        }
                        if excluded {
                            Text("バックアップ除外中")
                                .help("Time Machine のバックアップから除外されています。整理候補としては選択できます。")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("\(item.path)\n使用量で近くの階層を表示")
            Spacer()
            Button("Finder") { revealInFinder(item.path) }
        }
    }

    /// 前回の結果は照合情報を持たないため、種類で判断して移動時に照合し直す。
    private func isMovable(_ item: DiskCandidate) -> Bool {
        model.disk.isRestored ? item.kind.isMovableArtifact : item.canMoveToTrash
    }

    private func selectionSummary(_ selection: [DiskCandidate]) -> some View {
        let bytes = selection.reduce(0) { $0 + $1.bytes }
        let movable = !selection.isEmpty && selection.allSatisfy(isMovable)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("選択中 \(selection.count) 件").font(.headline)
                Spacer()
                Text(bytes.diskSize).monospacedDigit()
                Button("選択解除") { selected.removeAll() }.disabled(selected.isEmpty)
            }
            if let space = report.space {
                LabeledContent("整理後の空き容量の目安", value: min(space.total, space.free + bytes).diskSize)
            }
            Text("共有ファイルなどにより実際に空く容量は異なります。ゴミ箱への移動だけでは容量は空きません。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.disk.isRestored {
                Text("前回の結果です。ゴミ箱に移動する直前に、選んだフォルダを今の状態で確認します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !selection.isEmpty {
                if movable {
                    Button("選択した \(selection.count) 件をゴミ箱に移動…", role: .destructive) { confirming = true }
                        .disabled(model.isScanning || model.isCleaningUp)
                } else {
                    Text("「移動可」の成果物だけを選ぶとゴミ箱に移動できます。ほかの項目は Finder で確認してください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }
}

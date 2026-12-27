import AppKit
import SwiftUI

/// システム設定の Spotlight（検索のプライバシー）と Time Machine（バックアップから除外する項目）に入っている除外
struct SystemExclusionListView: View {
    let model: AppModel
    let filterText: String
    @Environment(AppNavigation.self) private var navigation
    @State private var sortOrder = [KeyPathComparator(\SystemExclusionEntry.path)]
    @State private var selection: Set<SystemExclusionEntry.ID> = []
    /// nil のときはすべての種類を出す
    @State private var kindFilter: SystemExclusionEntry.Kind?
    @State private var isConfirmingRemoval = false
    /// 追加用のシートに並べる、まだ追加していないファイルやフォルダ
    @State private var pendingItems: [PendingSystemExclusion] = []
    @State private var isAddSheetPresented = false
    @State private var isConsentPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if isHelperActive {
                Text("ここで追加した除外は、MahoPumice の「すべて外す」を実行しても残ります。ファイルやフォルダを一覧にドラッグして追加できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                entryTable
            } else if model.isPrivilegedFeaturesEnabled {
                unavailableNotice
            } else {
                PrivilegedFeaturesInvitation(
                    model: model,
                    icon: "gearshape",
                    title: "システム設定の除外の管理はオフです",
                    message: "有効にすると、システム設定で入れた Spotlight と Time Machine の除外を、ここで一覧・追加・削除できます。root 権限で動く補助プログラムを使うため、案内を確認してからオンにします。",
                    buttonTitle: "システム設定の除外を有効化"
                ) { isConsentPresented = true }
                Spacer()
            }
        }
        // この画面で有効化したときも、補助プログラムが使えるようになった時点で読み込む
        .task(id: isHelperActive) {
            if !model.isUpdatingSystemExclusions {
                await model.refreshSystemExclusions()
            }
        }
        // 一覧にドラッグしたものは、追加用のシートに並べてから追加する
        .dropDestination(for: URL.self) { urls, _ in
            guard isHelperActive, !model.isUpdatingSystemExclusions, !model.isCleaningUp else { return false }
            PendingSystemExclusion.append(urls, to: &pendingItems, existing: model.systemExclusions)
            isAddSheetPresented = true
            return true
        }
        .sheet(isPresented: $isAddSheetPresented) {
            SystemExclusionAddSheet(model: model, items: $pendingItems)
        }
        .sheet(isPresented: $isConsentPresented) {
            PrivilegedFeaturesConsentSheet(model: model)
        }
        .confirmationDialog("\(selectedEntries.count) 件の除外を外しますか？", isPresented: $isConfirmingRemoval) {
            Button("除外を外す", role: .destructive) {
                let entries = selectedEntries
                selection = []
                Task { await model.removeSystemExclusions(entries) }
            }
        } message: {
            Text("選んだ項目をシステム設定の除外から外します。Spotlight の再読み込みで負荷が上がったり、Time Machine の次のバックアップが大きくなったりすることがあります。MahoPumice でも除外している項目は、そちらの除外が残ります。")
        }
    }

    private var header: some View {
        HStack {
            if isHelperActive {
                let entries = matchingEntries
                Picker("種類", selection: $kindFilter) {
                    Text("すべて（\(entries.count)）")
                        .tag(SystemExclusionEntry.Kind?.none)
                    ForEach([SystemExclusionEntry.Kind.spotlight, .timeMachine], id: \.self) { kind in
                        Text("\(kind.label)（\(entries.filter { $0.kind == kind }.count)）")
                            .tag(Optional(kind))
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
            } else if model.isPrivilegedFeaturesEnabled {
                Text(model.spotlightState.summary)
                    .font(.headline)
            }
            Spacer()
            Button("読み直す") {
                Task { await model.refreshSystemExclusions() }
            }
            .disabled(!model.isPrivilegedFeaturesEnabled || model.isUpdatingSystemExclusions)
            Button("追加…") { isAddSheetPresented = true }
                .disabled(!isHelperActive || model.isUpdatingSystemExclusions)
            Button("選んだ除外を外す…") { isConfirmingRemoval = true }
                .disabled(!isHelperActive || selectedEntries.isEmpty || model.isUpdatingSystemExclusions)
        }
    }

    private var matchingEntries: [SystemExclusionEntry] {
        model.systemExclusions.filter { filterText.isEmpty || $0.path.localizedCaseInsensitiveContains(filterText) }
    }

    private var visibleEntries: [SystemExclusionEntry] {
        matchingEntries
            .filter { entry in kindFilter.map { entry.kind == $0 } ?? true }
            .sorted(using: sortOrder)
    }

    /// 絞り込みで隠れたものは外さない
    private var selectedEntries: [SystemExclusionEntry] {
        visibleEntries.filter { selection.contains($0.id) }
    }

    private var isHelperActive: Bool {
        if case .active = model.spotlightState { true } else { false }
    }

    private var appExcludedPaths: Set<String> {
        Set(model.data.records.map(\.path))
    }

    private var entryTable: some View {
        let appExcludedPaths = appExcludedPaths
        return Table(visibleEntries, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("種類", value: \.kindLabel)
                .width(90)
            TableColumn("パス", value: \.path) { entry in
                Text(entry.path.abbreviatedPath)
                    .help(entry.path)
                    .truncationMode(.middle)
            }
            TableColumn("容量") { entry in
                Text(model.disk.folderSizes[entry.path]?.diskSize ?? "—")
                    .help("ディスク使用量の最終スキャン時点の値です。未計測の項目は — で表示します。")
            }
            .width(80)
            TableColumn("状態", value: \.existenceLabel) { entry in
                Text(entry.existenceLabel)
                    .foregroundStyle(.secondary)
                    .help(entry.exists ? "" : "この場所にファイルやフォルダがないため、除外は効いていません")
            }
            .width(100)
            TableColumn("MahoPumice") { entry in
                Text(appExcludedPaths.contains(entry.path) ? "除外中" : "")
                    .foregroundStyle(.secondary)
            }
            .width(105)
            TableColumn("") { entry in
                Button("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                }
                .disabled(!entry.exists)
            }
            .width(70)
        }
        .onDeleteCommand {
            if !selectedEntries.isEmpty, !model.isUpdatingSystemExclusions {
                isConfirmingRemoval = true
            }
        }
        .overlay {
            if model.isUpdatingSystemExclusions && model.systemExclusions.isEmpty {
                ProgressView()
            }
        }
    }

    private var unavailableNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("システム設定の除外を読むには、補助プログラムが使える状態になっている必要があります。設定の「権限」タブで確認してください。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("権限を確認") {
                navigation.showSettings(.permissions)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

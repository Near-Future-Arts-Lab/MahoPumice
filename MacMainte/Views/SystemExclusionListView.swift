import AppKit
import SwiftUI

/// システム設定の Spotlight（検索のプライバシー）と Time Machine（バックアップから除外する項目）に入っている除外
struct SystemExclusionListView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var sortOrder = [KeyPathComparator(\SystemExclusionEntry.path)]
    @State private var selection: Set<SystemExclusionEntry.ID> = []
    @State private var filterText = ""
    /// nil のときはすべての種類を出す
    @State private var kindFilter: SystemExclusionEntry.Kind?
    @State private var isConfirmingRemoval = false
    /// 追加用のシートに並べる、まだ追加していないファイルやフォルダ
    @State private var pendingItems: [PendingSystemExclusion] = []
    @State private var isAddSheetPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text("システム設定などで入れた除外です。このアプリが付けた除外は含みません。「見つかりません」は、その場所に何もないため除外が効いていないものです。ファイルやフォルダをこのウインドウにドラッグすると、追加の画面が開きます。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if isHelperActive {
                entryTable
            } else {
                unavailableNotice
            }
            ErrorListView(errors: model.errors)
        }
        .padding()
        .frame(minWidth: 760, minHeight: 420)
        .disabled(model.isCleaningUp)
        .task { await model.refreshSystemExclusions() }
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
        .confirmationDialog("\(selectedEntries.count) 件の除外を外しますか？", isPresented: $isConfirmingRemoval) {
            Button("除外を外す", role: .destructive) {
                let entries = selectedEntries
                selection = []
                Task { await model.removeSystemExclusions(entries) }
            }
        } message: {
            Text("Spotlight の検索と Time Machine のバックアップの対象に戻ります。Spotlight はしばらく読み込み直しで負荷が上がり、Time Machine は次のバックアップが大きくなることがあります。「このアプリ」が除外中のものは、このアプリの除外として残ります。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(visibleEntries.count) 件を表示")
                    .font(.headline)
                Spacer()
                Button("読み直す") {
                    Task { await model.refreshSystemExclusions() }
                }
                .disabled(model.isUpdatingSystemExclusions)
                Button("追加…") { isAddSheetPresented = true }
                    .disabled(!isHelperActive || model.isUpdatingSystemExclusions)
                Button("選んだ除外を外す…") { isConfirmingRemoval = true }
                    .disabled(selectedEntries.isEmpty || model.isUpdatingSystemExclusions)
            }
            HStack {
                Picker("種類", selection: $kindFilter) {
                    Text("すべて（\(model.systemExclusions.count)）")
                        .tag(SystemExclusionEntry.Kind?.none)
                    ForEach([SystemExclusionEntry.Kind.spotlight, .timeMachine], id: \.self) { kind in
                        Text("\(kind.label)（\(model.systemExclusions.filter { $0.kind == kind }.count)）")
                            .tag(Optional(kind))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                TextField("パスで絞り込み", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
        }
    }

    private var visibleEntries: [SystemExclusionEntry] {
        model.systemExclusions
            .filter { entry in kindFilter.map { entry.kind == $0 } ?? true }
            .filter { filterText.isEmpty || $0.path.localizedCaseInsensitiveContains(filterText) }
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
            TableColumn("状態", value: \.existenceLabel) { entry in
                Text(entry.existenceLabel)
                    .foregroundStyle(.secondary)
            }
            .width(80)
            TableColumn("このアプリ") { entry in
                Text(appExcludedPaths.contains(entry.path) ? "除外中" : "")
                    .foregroundStyle(.secondary)
            }
            .width(64)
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
            Text(model.spotlightState.summary)
            Text("システム設定の除外を読むには、補助プログラムが使える状態になっている必要があります。設定の「権限」タブで確認してください。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("設定を開く") {
                openWindow(id: WindowID.settings)
                NSApp.activate()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

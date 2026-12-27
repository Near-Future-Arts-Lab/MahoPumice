import AppKit
import MahoPumiceKit
import SwiftUI

struct UpdateExclusionsButton: View {
    let model: AppModel

    var body: some View {
        Button(model.isScanning ? "除外対象を更新中…" : "除外を更新", systemImage: "arrow.clockwise") {
            Task { await model.scanNow() }
        }
        .disabled(model.isScanning || model.isCleaningUp)
        .help("除外ルールに合うフォルダを探し、Time Machine と設定済みの Spotlight に除外を反映します。")
    }
}

struct ExclusionListView: View {
    let model: AppModel
    let filterText: String
    @State private var isConsentPresented = false
    @State private var sortOrder = [KeyPathComparator(\ExclusionRecord.excludedAt, order: .reverse)]

    var body: some View {
        let records = model.data.records.filter { matches($0.path) }
        let ignored = model.data.ignored.filter { matches($0.path) }
        VStack(alignment: .leading, spacing: 12) {
            header(records)
            if let date = model.data.lastScanAt {
                Text("前回の更新 \(date.formatted(date: .numeric, time: .shortened))　Time Machine 追加・再適用 \(model.data.lastScanNewCount) 件")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let report = model.disk.report {
                let summary = ExclusionSizeSummary(paths: records.map(\.path), sizes: model.disk.folderSizes)
                Text("計測済み \(summary.measured) / \(records.count) 件　合計 \(summary.bytes.diskSize)（重複を除く）　\(report.scannedAt.formatted(date: .numeric, time: .shortened)) 時点")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(model.isPrivilegedFeaturesEnabled
                 ? "Time Machine のバックアップから除外したフォルダです。Spotlight の除外を設定すると、名前が「.」で始まらないフォルダを検索からも除外します。"
                 : "Time Machine のバックアップから除外したフォルダです。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.isPrivilegedFeaturesEnabled {
                PrivilegedFeaturesInvitation(
                    model: model,
                    icon: "magnifyingglass",
                    title: "Spotlight の除外はオフです",
                    message: "有効にすると、node_modules などのフォルダを Spotlight の検索からも除外できます。root 権限で動く補助プログラムを使うため、案内を確認してからオンにします。",
                    buttonTitle: "Spotlight の除外を有効化"
                ) { isConsentPresented = true }
            }
            recordTable(records)
            if !ignored.isEmpty {
                ignoredSection(ignored)
            }
        }
        .sheet(isPresented: $isConsentPresented) {
            PrivilegedFeaturesConsentSheet(model: model)
        }
    }

    private func matches(_ path: String) -> Bool {
        filterText.isEmpty || path.localizedCaseInsensitiveContains(filterText)
    }

    private func header(_ records: [ExclusionRecord]) -> some View {
        HStack {
            Text(filterText.isEmpty ? "\(records.count) 件を除外中" : "\(records.count) 件を表示")
                .font(.headline)
            Text(kindCounts(records))
                .foregroundStyle(.secondary)
            Spacer()
            Button("フォルダを手動で追加…", action: chooseFolders)
                .disabled(model.isScanning)
        }
    }

    private func kindCounts(_ records: [ExclusionRecord]) -> String {
        ExclusionKind.allCases
            .map { kind in "\(kind.label) \(records.filter { $0.kind == kind }.count)" }
            .joined(separator: " / ")
    }

    private func recordTable(_ records: [ExclusionRecord]) -> some View {
        Table(records.sorted(using: sortOrder), sortOrder: $sortOrder) {
            TableColumn("名前", value: \.name)
                .width(min: 90, ideal: 110, max: 150)
            TableColumn("パス", value: \.path) { record in
                Text(record.path.abbreviatedPath)
                    .help(record.path)
                    .truncationMode(.middle)
            }
            TableColumn("種類") { record in
                Text(record.kind.label)
            }
            .width(48)
            TableColumn("容量") { record in
                Text(model.disk.folderSizes[record.path]?.diskSize ?? "—")
                    .help("ディスク使用量の最終スキャン時点の値です。未計測の項目は — で表示します。")
            }
            .width(80)
            TableColumn("Spotlight") { record in
                let isTarget = record.isSpotlightTarget && model.isPrivilegedFeaturesEnabled
                Text(isTarget ? "除外対象" : record.isSpotlightTarget ? "オフ" : "対象外")
                    .foregroundStyle(isTarget ? .primary : .secondary)
                    .help(record.isSpotlightTarget ? model.spotlightState.summary : "名前が . で始まるフォルダは、もともと Spotlight に登録されません")
            }
            .width(64)
            TableColumn("日時", value: \.excludedAt) { record in
                Text(record.excludedAt.formatted(date: .numeric, time: .shortened))
            }
            .width(min: 110, ideal: 130, max: 150)
            TableColumn("") { record in
                HStack {
                    Button("Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)])
                    }
                    Button("解除") {
                        Task { await model.unexclude(record) }
                    }
                    .disabled(model.isScanning)
                }
            }
            .width(120)
        }
    }

    private func ignoredSection(_ ignored: [IgnoredFolder]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("自動で除外しないフォルダ（\(ignored.count) 件）")
                .font(.headline)
            Text("解除したフォルダです。「元に戻す」で、もう一度除外します。")
                .font(.caption)
                .foregroundStyle(.secondary)
            List(ignored) { folder in
                HStack {
                    Text(folder.path.abbreviatedPath)
                        .truncationMode(.middle)
                        .help(folder.path)
                    Spacer()
                    Text(folder.ignoredAt.formatted(date: .numeric, time: .shortened))
                        .foregroundStyle(.secondary)
                    Button("元に戻す") {
                        Task { await model.restore(folder) }
                    }
                    .disabled(model.isScanning)
                }
            }
            .frame(minHeight: 60, maxHeight: 140)
        }
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "除外する"
        panel.message = "Time Machine のバックアップから除外するフォルダを選んでください。Spotlight の除外が有効な場合は、名前が「.」で始まらないフォルダを検索からも除外します。"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await model.addManual(urls) }
    }
}

struct ErrorListView: View {
    let errors: [String]

    var body: some View {
        if !errors.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(errors, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

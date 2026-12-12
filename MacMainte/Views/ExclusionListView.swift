import AppKit
import MacMainteKit
import SwiftUI

struct ExclusionListView: View {
    let model: AppModel
    @State private var sortOrder = [KeyPathComparator(\ExclusionRecord.excludedAt, order: .reverse)]
    @State private var filterText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            recordTable
            if !model.data.ignored.isEmpty {
                ignoredSection
            }
            ErrorListView(errors: model.errors)
        }
        .padding()
        .frame(minWidth: 760, minHeight: 420)
        .disabled(model.isCleaningUp)
    }

    private var header: some View {
        HStack {
            Text("\(model.data.records.count) 件を除外中")
                .font(.headline)
            Text(kindCounts)
                .foregroundStyle(.secondary)
            Spacer()
            TextField("パスで絞り込み", text: $filterText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
            Button("フォルダを手動で追加…", action: chooseFolders)
                .disabled(model.isScanning)
            Button(model.isScanning ? "探しています…" : "今すぐ探す") {
                Task { await model.scanNow() }
            }
            .disabled(model.isScanning)
        }
    }

    private var kindCounts: String {
        ExclusionKind.allCases
            .map { kind in "\(kind.label) \(model.data.records.filter { $0.kind == kind }.count)" }
            .joined(separator: " / ")
    }

    private var visibleRecords: [ExclusionRecord] {
        let filtered = filterText.isEmpty
            ? model.data.records
            : model.data.records.filter { $0.path.localizedCaseInsensitiveContains(filterText) }
        return filtered.sorted(using: sortOrder)
    }

    private var recordTable: some View {
        Table(visibleRecords, sortOrder: $sortOrder) {
            TableColumn("名前", value: \.name)
                .width(min: 90, ideal: 110)
            TableColumn("パス", value: \.path) { record in
                Text(record.path.abbreviatedPath)
                    .help(record.path)
                    .truncationMode(.middle)
            }
            TableColumn("種類") { record in
                Text(record.kind.label)
            }
            .width(48)
            TableColumn("Spotlight") { record in
                Text(record.isSpotlightTarget ? "除外" : "対象外")
                    .foregroundStyle(record.isSpotlightTarget ? .primary : .secondary)
                    .help(record.isSpotlightTarget ? "" : "名前が . で始まるフォルダは、もともと Spotlight に登録されません")
            }
            .width(64)
            TableColumn("日時", value: \.excludedAt) { record in
                Text(record.excludedAt.formatted(date: .numeric, time: .shortened))
            }
            .width(min: 110, ideal: 130)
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

    private var ignoredSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("自動で除外しないフォルダ（\(model.data.ignored.count) 件）")
                .font(.headline)
            Text("解除したフォルダです。「元に戻す」で、もう一度除外します。")
                .font(.caption)
                .foregroundStyle(.secondary)
            List(model.data.ignored) { folder in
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
        panel.message = "Time Machine と Spotlight から外すフォルダを選んでください"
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

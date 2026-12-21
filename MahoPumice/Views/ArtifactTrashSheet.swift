import MahoPumiceKit
import SwiftUI

struct ArtifactTrashSheet: View {
    let plan: DiskCleanup
    let busy: Bool
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var warning: String {
        switch plan.action {
        case .emptyTrash:
            "選択したディスクのゴミ箱から、一覧に表示しきれない項目とフォルダの中身も含めて完全に削除します。この操作は取り消せません。"
        case .clearCache:
            "下記のフォルダの中身をゴミ箱に移動します。使用中のアプリやビルドを終了してください。次回の起動やビルドに時間がかかる場合があります。"
        case .move:
            "フォルダの中身もすべて移動します。対象を使うアプリや開発サーバーを終了し、必要なファイルがないか確認してください。移動後に依存関係の再インストールや再ビルドが必要になることがあります。"
        case .finder: ""
        }
    }

    private struct Preview {
        let folder: CleanupFolder
        let entries: ArraySlice<CleanupFolder.Entry>
    }

    private var trashPreviews: [Preview] {
        zip(plan.folders, plan.previewCounts).map { folder, count in
            Preview(folder: folder, entries: folder.preview.prefix(count))
        }
    }

    var body: some View {
        let permanent = plan.action == .emptyTrash
        let previews = permanent ? trashPreviews : []
        VStack(alignment: .leading, spacing: 12) {
            Text(permanent ? "ゴミ箱の \(plan.entryCount.formatted()) 件を完全に削除しますか？" : "\(plan.action.title)（\(plan.items.count) 件）")
                .font(.headline)
            Text(warning).fixedSize(horizontal: false, vertical: true)
            if permanent {
                List(previews, id: \.folder.path) { preview in
                    Section {
                        ForEach(preview.entries, id: \.name) { entry in
                            Text(entry.name).textSelection(.enabled)
                        }
                    } header: {
                        Text("\(preview.folder.volume?.name ?? preview.folder.path) ・ \(preview.folder.entries.count.formatted()) 件 ・ 計測時 \((preview.folder.volume?.bytes ?? 0).diskSize)")
                    }
                }
                let remaining = plan.entryCount - previews.reduce(0) { $0 + $1.entries.count }
                if remaining > 0 {
                    Text("ほか \(remaining.formatted()) 件も削除されます").font(.headline)
                }
            } else {
                List(plan.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Text("\(item.kind.title) ・ 計測時 \(item.bytes.diskSize)").foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            HStack {
                if !permanent { Text("ゴミ箱は空にしません。").foregroundStyle(.secondary) }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(permanent ? "完全に削除" : plan.action.title, role: .destructive, action: confirm)
                    .disabled(busy)
            }
        }
        .padding(20)
        .frame(width: 620, height: 410)
    }
}

struct TrashVolumePicker: View {
    let preselectHome: Bool
    let submit: ([TrashVolume]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var volumes: [TrashVolume] = []
    @State private var selected: Set<String> = []
    @State private var revision = 0
    @State private var loading = true
    @State private var failure: String?

    private var targets: [TrashVolume] {
        volumes.filter { selected.contains($0.id) && $0.issue == nil && !$0.isEmpty }
    }

    var body: some View {
        let chosen = targets
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ディスク別のゴミ箱").font(.headline)
                Spacer()
                Button("更新", systemImage: "arrow.clockwise") {
                    selected.removeAll()
                    volumes.removeAll()
                    loading = true
                    revision += 1
                }
                .disabled(loading)
            }
            Text("空にするゴミ箱を選んでください。次の画面で削除する項目を確認できます。")
            if loading {
                ProgressView("ゴミ箱の容量を確認中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                ContentUnavailableView("ゴミ箱を確認できません", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if volumes.isEmpty {
                ContentUnavailableView("ゴミ箱が見つかりません", systemImage: "trash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(volumes) { volume in
                    HStack {
                        Toggle(volume.name, isOn: Binding(
                            get: { selected.contains(volume.id) },
                            set: { if $0 { selected.insert(volume.id) } else { selected.remove(volume.id) } }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(volume.issue != nil || volume.isEmpty)
                        .help(volume.id)
                        Spacer()
                        if let issue = volume.issue {
                            Text(issue).foregroundStyle(.secondary).font(.callout)
                        } else if volume.isEmpty {
                            Text("空です").foregroundStyle(.secondary)
                        } else {
                            Text(volume.bytes.diskSize).monospacedDigit()
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
            HStack {
                Text("選択中 \(chosen.count) 件 ・ 合計 \(chosen.reduce(Int64(0)) { $0 + $1.bytes }.diskSize)")
                    .monospacedDigit()
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("確認へ") { submit(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620, height: 390)
        .task(id: revision) {
            failure = nil
            let worker = Task.detached(priority: .userInitiated) { try TrashVolume.discover() }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                volumes = result
                if revision == 0, preselectHome,
                   let home = result.first(where: { $0.isHome && $0.issue == nil && !$0.isEmpty }) {
                    selected = [home.id]
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            loading = false
        }
    }
}

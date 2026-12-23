import AppKit
import MahoPumiceKit
import SwiftUI

extension Int64 {
    var diskSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

func revealInFinder(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

struct DiskUsageView: View {
    let model: AppModel
    private var disk: DiskUsageModel { model.disk }
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        VStack(spacing: 0) {
            if let message = disk.message {
                HStack {
                    Label(message, systemImage: "info.circle")
                        .textSelection(.enabled)
                    Spacer()
                    Button("閉じる") { disk.message = nil }
                }
                .padding()
                Divider()
            }
            if disk.stopTrash != nil {
                HStack(spacing: 12) {
                    if let total = disk.trashTotal {
                        ProgressView(value: Double(disk.trashCount), total: Double(max(1, total)))
                        Text("ゴミ箱の中身を削除中　直下 \(disk.trashCount.formatted()) / \(total.formatted()) 件を処理")
                    } else {
                        ProgressView().controlSize(.small)
                        Text("ゴミ箱を確認中　直下 \(disk.trashCount.formatted()) 件を確認")
                        Spacer()
                    }
                    Button(disk.isStoppingTrash ? "中止中…" : "キャンセル") { disk.cancelTrash() }
                        .disabled(disk.isStoppingTrash)
                }
                .monospacedDigit()
                .padding()
                Divider()
            } else if disk.isMoving {
                ProgressView("整理中…").padding(8)
            }
            if let root = disk.scanningRoot {
                scanProgress(root)
            } else if let report = disk.report {
                DiskReportView(model: model, report: report)
                    .id(report.scannedAt)
                    .disabled(disk.isMoving)
            } else {
                ContentUnavailableView {
                    Label("ディスク使用量を調べる", systemImage: "internaldrive")
                } description: {
                    Text("フォルダの大きさと整理候補を集計します。ホーム全体のスキャンには数分かかることがあります。")
                } actions: {
                    Button("フォルダを選択…", action: chooseRoot)
                    Button("ホームをスキャン") { model.scanDisk(home) }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 680, minHeight: 540)
        .toolbar {
            if let report = disk.report, disk.scanningRoot == nil, !disk.isMoving {
                ToolbarItem {
                    Menu("場所を変更", systemImage: "folder") {
                        Button("ホームをスキャン") { model.scanDisk(home) }
                        Button("フォルダを選択…", action: chooseRoot)
                        Divider()
                        Button("保存した結果を消去") { Task { await disk.clear() } }
                    }
                    .help("場所を変更")
                }
                // macOS 26 以降は隣り合うボタンが1つの背景にまとめられるため、間を空けて分ける。
                if #available(macOS 26.0, *) { ToolbarSpacer(.fixed) }
                ToolbarItem {
                    Button("再スキャン", systemImage: "arrow.clockwise") {
                        model.scanDisk(URL(fileURLWithPath: report.root.path))
                    }
                    .help("同じ場所を再スキャン")
                }
            }
        }
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "スキャン"
        if panel.runModal() == .OK, let url = panel.url { model.scanDisk(url) }
    }

    private func scanProgress(_ root: URL) -> some View {
        VStack(spacing: 14) {
            ProgressView()
            Text(disk.isCancelling ? "中止しています…" : "\(root.path.abbreviatedPath) をスキャン中")
                .font(.headline)
            if let progress = disk.progress {
                Text("\(progress.itemCount) 項目　\(progress.bytes.diskSize)")
                    .monospacedDigit()
                Text(progress.directory.abbreviatedPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button("スキャンを中止") { disk.cancel() }
                .disabled(disk.isCancelling)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DiskReportView: View {
    let model: AppModel
    let report: DiskReport
    @Environment(DetailState.self) private var detail
    @State private var trail: [DiskFolder] = []
    @State private var selected: Set<String> = []

    var body: some View {
        @Bindable var detail = detail
        VStack(spacing: 0) {
            HStack {
                Picker("表示", selection: $detail.showingCandidates) {
                    Text("使用量").tag(false)
                    Text("整理候補").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Text(report.root.path.abbreviatedPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(report.root.path)
                Text("\(model.disk.isRestored ? "前回 " : "")\(report.scannedAt.formatted(date: .numeric, time: .shortened)) ・ \(Int(report.elapsed)) 秒")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 20).padding(.top, 16)
            HStack(spacing: 12) {
                metric("スキャン済み", bytes: report.root.bytes)
                if let space = report.space {
                    metric("計測時の空き / \(space.total.diskSize)", bytes: space.free)
                    metric("未集計の使用量", bytes: max(0, space.total - space.free - report.root.bytes))
                        .help("ボリュームの使用量から今回集計した容量を引いた概算です。ほかのフォルダや読み取れなかった項目などが含まれます。")
                }
                metric("再生成できる候補", bytes: total(review: false), color: .green)
                metric("要確認", bytes: total(review: true), color: .orange)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            if detail.showingCandidates {
                DiskCandidatesView(model: model, report: report, selected: $selected, reveal: reveal)
            } else {
                DiskExplorerView(model: model, report: report, trail: $trail)
            }
            if report.skippedCount > 0 {
                Divider()
                Label("\(report.skippedCount) 件を読み取れなかったため、表示は集計できた範囲のみです。アクセス権を確認してください。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .onAppear {
            if detail.scannedAt == report.scannedAt {
                if let path = detail.folderPath { trail = route(to: path) }
            } else {
                detail.scannedAt = report.scannedAt
                detail.folderPath = nil
                detail.candidateQuery = ""
                detail.showingCandidates = false
            }
        }
        .onChange(of: trail.last?.path) { _, path in detail.folderPath = path }
    }

    private func total(review: Bool) -> Int64 {
        report.candidates.filter { $0.kind.needsReview == review }.reduce(0) { $0 + $1.bytes }
    }

    private func metric(_ title: String, bytes: Int64, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(bytes.diskSize).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reveal(_ path: String) {
        trail = route(to: path, includeTarget: false)
        detail.showingCandidates = false
    }

    private func route(to path: String, includeTarget: Bool = true) -> [DiskFolder] {
        var folder = report.root
        var route: [DiskFolder] = []
        while let child = folder.children.first(where: {
            (includeTarget && path == $0.path) || path.hasPrefix($0.path + "/")
        }) {
            route.append(child)
            folder = child
        }
        return route
    }
}

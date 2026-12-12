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
            if disk.isMoving {
                ProgressView("ゴミ箱に移動中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let root = disk.scanningRoot {
                scanProgress(root)
            } else if let report = disk.report {
                DiskReportView(model: model, report: report)
                    .id(report.scannedAt)
            } else {
                ContentUnavailableView {
                    Label("ディスク使用量を調べる", systemImage: "internaldrive")
                } description: {
                    Text("フォルダの大きさと整理候補を集計します。ホーム全体のスキャンには数分かかることがあります。")
                } actions: {
                    if let previous = disk.lastMovedRoot, previous != home {
                        Button("前の場所を再スキャン") { model.scanDisk(previous) }
                            .help(previous.path)
                    }
                    Button("フォルダを選択…", action: chooseRoot)
                    Button("ホームをスキャン") { model.scanDisk(home) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(minWidth: 940, minHeight: 550)
        .toolbar {
            if let report = disk.report, disk.scanningRoot == nil, !disk.isMoving {
                ToolbarItemGroup {
                    Menu("場所を変更", systemImage: "folder") {
                        Button("ホームをスキャン") { model.scanDisk(home) }
                        Button("フォルダを選択…", action: chooseRoot)
                        Divider()
                        Button("保存した結果を消去") { Task { await disk.clear() } }
                    }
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
    @State private var trail: [DiskFolder] = []
    @State private var selected: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                metric("スキャン済み", bytes: report.root.bytes)
                if let space = report.space {
                    metric("計測時の空き / \(space.total.diskSize)", bytes: space.free)
                    metric("未集計の使用量", bytes: max(0, space.total - space.free - report.root.bytes))
                        .help("ボリュームの使用量から今回集計した容量を引いた概算です。ほかのフォルダや読み取れなかった項目などが含まれます。")
                }
                metric("再生成できる候補", bytes: total(review: false), color: .green)
                metric("要確認", bytes: total(review: true), color: .orange)
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(report.root.path.abbreviatedPath)
                        .truncationMode(.middle)
                        .help(report.root.path)
                    Text("\(model.disk.isRestored ? "前回 " : "")\(report.scannedAt.formatted(date: .numeric, time: .shortened)) ・ \(Int(report.elapsed)) 秒")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .padding()
            Divider()
            HSplitView {
                DiskExplorerView(model: model, report: report, trail: $trail)
                    .frame(minWidth: 520)
                DiskCandidatesView(model: model, report: report, selected: $selected, reveal: reveal)
                    .frame(minWidth: 340, idealWidth: 380, maxWidth: 420)
            }
            if report.skippedCount > 0 {
                Divider()
                Label("\(report.skippedCount) 件を読み取れなかったため、表示は集計できた範囲のみです。アクセス権を確認してください。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
    }

    private func total(review: Bool) -> Int64 {
        report.candidates.filter { $0.kind.needsReview == review }.reduce(0) { $0 + $1.bytes }
    }

    private func metric(_ title: String, bytes: Int64, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(bytes.diskSize).font(.title2.weight(.semibold)).foregroundStyle(color)
        }
        .fixedSize()
    }

    private func reveal(_ path: String) {
        var folder = report.root
        var route: [DiskFolder] = []
        while let child = folder.children.first(where: { path.hasPrefix($0.path + "/") }) {
            route.append(child)
            folder = child
        }
        trail = route
    }
}

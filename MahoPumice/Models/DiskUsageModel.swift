import Foundation
import MahoPumiceKit
import Observation

struct ExclusionSizeSummary {
    let measured: Int
    let bytes: Int64

    init(paths: [String], sizes: [String: Int64]) {
        let known = Set(paths.filter { sizes[$0] != nil })
        measured = known.count
        bytes = known.reduce(0) { sum, path in
            var parent = path
            while !parent.isEmpty && parent != "/" {
                parent = (parent as NSString).deletingLastPathComponent
                if known.contains(parent) { return sum }
            }
            return sum + (sizes[path] ?? 0)
        }
    }
}

@Observable
@MainActor
final class DiskUsageModel {
    let alerts = DiskSpaceAlerts()
    private let store: DiskReportStore
    private(set) var report: DiskReport?
    private(set) var folderSizes: [String: Int64] = [:]
    private(set) var homeSpace: VolumeSpace?
    private(set) var isRestored = false
    private(set) var scanningRoot: URL?
    private(set) var progress: DiskScanProgress?
    private(set) var isCancelling = false
    private(set) var isMoving = false
    private(set) var lastMovedRoot: URL?
    var message: String?
    @ObservationIgnored private var worker: Task<DiskReport, Error>?
    @ObservationIgnored private var monitor: Task<Void, Never>?

    init(store: DiskReportStore) {
        self.store = store
    }

    func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refreshSpace()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        Task { await restore() }
    }

    func restore() async {
        guard let saved = await store.load(), report == nil, worker == nil else { return }
        setReport(saved, restored: true)
    }

    private func refreshSpace() {
        homeSpace = VolumeSpace(at: FileManager.default.homeDirectoryForCurrentUser)
        if let space = homeSpace {
            Task { await alerts.check(free: space.free) }
        }
    }

    private func setReport(_ value: DiskReport?, restored: Bool) {
        report = value
        folderSizes = value?.folderSizes ?? [:]
        isRestored = restored
    }

    func clear() async {
        guard !isMoving, worker == nil else { return }
        do {
            try await store.clear()
            setReport(nil, restored: false)
            message = nil
        } catch {
            message = "前回の結果を消せませんでした。\(error.localizedDescription)"
        }
    }

    func scan(_ url: URL, tracking: Set<String> = []) {
        guard worker == nil, !isMoving else { return }
        let root = url.standardizedFileURL
        scanningRoot = root
        message = nil
        let update: @Sendable (DiskScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                if self?.scanningRoot == root { self?.progress = progress }
            }
        }
        let task = Task.detached(priority: .utility) {
            try DiskUsageScanner().scan(root: root, tracking: tracking, progress: update)
        }
        worker = task
        Task {
            defer {
                worker = nil
                scanningRoot = nil
                progress = nil
                isCancelling = false
            }
            do {
                let result = try await task.value
                guard !task.isCancelled else { return }
                setReport(result, restored: false)
                lastMovedRoot = nil
                refreshSpace()
                do {
                    try await store.save(result)
                } catch {
                    message = "スキャン結果を保存できませんでした。\(error.localizedDescription)"
                }
            } catch is CancellationError {
                // 中止や失敗で前の結果を失わないよう、完了したものだけを採用する。
            } catch {
                message = "\(root.path) を読み取れません。場所とアクセス権を確認してください。\(error.localizedDescription)"
            }
        }
    }

    func cancel() {
        guard let worker else { return }
        isCancelling = true
        worker.cancel()
    }

    func moveToTrash(_ paths: Set<String>, scannedAt: Date) async {
        guard let report, !isRestored, report.scannedAt == scannedAt, !paths.isEmpty,
              worker == nil, !isMoving else { return }
        let items = report.candidates.filter { paths.contains($0.path) }
        guard items.count == paths.count, items.allSatisfy(\.canMoveToTrash) else { return }
        isMoving = true
        defer { isMoving = false }
        let result = await Task.detached(priority: .userInitiated) {
            ArtifactTrash.move(items)
        }.value
        if result.moved > 0 {
            lastMovedRoot = URL(fileURLWithPath: report.root.path)
            setReport(nil, restored: false)
            do {
                try await store.clear()
            } catch {
                message = result.summary + "\n前回の結果を消去できませんでした。再スキャンしてください。"
                return
            }
        }
        message = result.summary
    }
}

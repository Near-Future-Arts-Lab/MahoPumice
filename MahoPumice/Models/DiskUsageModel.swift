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
    private(set) var trashCount = 0
    private(set) var trashTotal: Int?
    private(set) var isStoppingTrash = false
    private(set) var stopTrash: (() -> Void)?
    @ObservationIgnored private var trashID: UUID?
    var message: String?
    @ObservationIgnored private var worker: Task<DiskReport, Error>?

    init(store: DiskReportStore) {
        self.store = store
    }

    func restore() async {
        guard let saved = await store.load(), report == nil, worker == nil else { return }
        setReport(saved, restored: true)
    }

    func updateSpace(_ space: VolumeSpace?, interrupted: Bool = false) {
        homeSpace = space
        Task { await alerts.check(free: space?.free, interrupted: interrupted) }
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
                updateSpace(VolumeSpace(at: FileManager.default.homeDirectoryForCurrentUser))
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

    func cancelTrash() {
        guard let stopTrash else { return }
        isStoppingTrash = true
        stopTrash()
    }

    // 読み取りと削除は同時に走らせず、進捗の描画は最大で毎秒10回に抑える。
    private func trashWork<T: Sendable>(
        total: Int?, operation: @escaping @Sendable ((Int) -> Void) throws -> T
    ) async throws -> T {
        let id = UUID()
        trashID = id
        trashCount = 0
        trashTotal = total
        message = nil
        let publish: @Sendable (Int) -> Void = { [weak self] count in
            Task { @MainActor in
                guard let self, self.trashID == id else { return }
                self.trashCount = max(self.trashCount, count)
            }
        }
        let task = Task.detached(priority: .userInitiated) {
            var next = ContinuousClock.now
            return try operation { count in
                let now = ContinuousClock.now
                if now >= next || count == total {
                    next = now + .milliseconds(100)
                    publish(count)
                }
            }
        }
        stopTrash = { task.cancel() }
        defer {
            stopTrash = nil
            trashID = nil
            isStoppingTrash = false
        }
        let value = try await task.value
        if total == nil, task.isCancelled { throw CancellationError() }
        return value
    }

    func prepareTrash(_ volumes: [TrashVolume], scannedAt: Date) async throws -> DiskCleanup {
        guard !isMoving, worker == nil, report?.scannedAt == scannedAt else { throw CancellationError() }
        isMoving = true
        defer { isMoving = false }
        return try await trashWork(total: nil) { progress in
            try DiskCleanup(volumes: volumes, scannedAt: scannedAt, progress: progress)
        }
    }

    func clean(_ plan: DiskCleanup) async {
        let paths = Set(plan.items.map(\.path))
        guard let report, report.scannedAt == plan.scannedAt,
              worker == nil, !isMoving, plan.action != .finder else { return }
        let restored = isRestored
        if plan.action == .emptyTrash {
            guard plan.entryCount > 0, plan.folders.allSatisfy({ $0.volume != nil }) else { return }
        } else {
            let items = report.candidates.filter { paths.contains($0.path) }
            guard !paths.isEmpty, items.count == paths.count,
                  items.allSatisfy({ $0.action(restored: restored) == plan.action }) else { return }
        }
        isMoving = true
        defer { isMoving = false }
        let result: ArtifactTrash.Result
        if plan.action == .emptyTrash {
            do {
                result = try await trashWork(total: plan.entryCount) { progress in
                    plan.perform(restored: restored, progress: progress)
                }
            } catch {
                message = "ゴミ箱の削除を完了できませんでした。再スキャンしてください。"
                return
            }
        } else {
            result = await Task.detached(priority: .userInitiated) {
                plan.perform(restored: restored)
            }.value
        }
        let summary = result.summary(for: plan.action)
        updateSpace(VolumeSpace(at: FileManager.default.homeDirectoryForCurrentUser))
        // 外部ディスクの整理分をホームの容量から差し引かない。
        let removed = result.movedPaths.intersection(report.candidates.map(\.path))
        if !removed.isEmpty {
            // ホーム全体の再スキャンは時間がかかるため、移動した分を差し引いて結果を使い続ける。
            let updated = report.removing(removed)
            setReport(updated, restored: restored)
            do {
                try await store.save(updated)
            } catch {
                message = summary + "\n更新した結果を保存できませんでした。\(error.localizedDescription)"
                return
            }
        }
        message = summary
    }
}

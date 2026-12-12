import Foundation
import MacMainteKit
import Observation

@Observable
@MainActor
final class DiskUsageModel {
    private(set) var report: DiskReport?
    private(set) var scanningRoot: URL?
    private(set) var progress: DiskScanProgress?
    private(set) var isCancelling = false
    var message: String?
    @ObservationIgnored private var worker: Task<DiskReport, Error>?

    func scan(_ url: URL) {
        guard worker == nil else { return }
        let root = url.standardizedFileURL
        scanningRoot = root
        message = nil
        let update: @Sendable (DiskScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                if self?.scanningRoot == root { self?.progress = progress }
            }
        }
        let task = Task.detached(priority: .utility) {
            try DiskUsageScanner().scan(root: root, progress: update)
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
                if !task.isCancelled { report = result }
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
}

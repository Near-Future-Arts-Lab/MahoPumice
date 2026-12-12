import Foundation
import MahoPumiceKit

enum ProcessListError: LocalizedError {
    case psFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .psFailed(let status): "ps が終了コード \(status) で失敗しました"
        }
    }
}

/// Spotlight や iCloud などの常駐プロセスの CPU 使用率を、決まった間隔で ps を読んで測る
@MainActor
final class ProcessLoadMonitor {
    static let sampleInterval: Duration = .seconds(5 * 60)
    static let thresholdPercent: Double = 20
    static let sustainedDuration: TimeInterval = 10 * 60
    /// 長く続いているときも、続いている長さを出せるよう1日分を残す
    private static let maxHistoryCount = 24 * 60 / 5

    private var task: Task<Void, Never>?
    private var previous: ProcessSnapshot?
    private var lastDate: Date?
    private var history: [LoadInterval] = []

    func start(onUpdate: @escaping @MainActor (ProcessLoadState) async -> Void) {
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self {
                await onUpdate(await measure())
                do {
                    try await Task.sleep(for: Self.sampleInterval)
                } catch {
                    return
                }
            }
        }
    }

    private func measure() async -> ProcessLoadState {
        let snapshot: ProcessSnapshot
        do {
            snapshot = try await Task.detached(priority: .utility) { try Self.readSnapshot() }.value
        } catch {
            previous = nil
            history.removeAll()
            return .failed(error.localizedDescription)
        }
        let now = Date()
        defer {
            previous = snapshot
            lastDate = now
        }
        guard let previous, let lastDate, (0...420).contains(now.timeIntervalSince(lastDate)),
              abs(now.timeIntervalSince(lastDate) - (snapshot.uptime - previous.uptime)) <= 5 else {
            history.removeAll()
            return .measuring
        }

        let interval = ProcessLoadCalculator.interval(from: previous, to: snapshot)
        history.append(interval)
        history = Array(history.suffix(Self.maxHistoryCount))
        let sustained = SustainedLoadDetector.detect(
            history: history,
            thresholdPercent: Self.thresholdPercent,
            minimumDuration: Self.sustainedDuration
        )
        return .measured(latest: interval, sustained: sustained)
    }

    /// ps は setuid root なので、root や別のユーザーで動く mds なども読める
    private nonisolated static func readSnapshot() throws -> ProcessSnapshot {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,time=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        // 出力がパイプに収まりきらないと ps が書き込みで止まるので、終了を待つ前に読み切る
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // 測定の間の長さは、スリープ中に進まない時計で測る（スリープ中は CPU 時間も増えないため）
        let uptime = ProcessInfo.processInfo.systemUptime
        guard process.terminationStatus == 0 else {
            throw ProcessListError.psFailed(process.terminationStatus)
        }
        let processes = ProcessListParser.parse(String(decoding: output, as: UTF8.self))
            .filter { WatchedProcesses.contains($0.name) }
        return ProcessSnapshot(uptime: uptime, processes: processes)
    }
}

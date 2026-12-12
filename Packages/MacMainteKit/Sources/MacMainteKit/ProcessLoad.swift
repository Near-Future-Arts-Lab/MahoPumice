import Foundation

/// ある時点で読んだプロセスの一覧
public struct ProcessSnapshot: Equatable, Sendable {
    /// 読んだ時点の、起動からの時間（秒）。スリープ中は CPU 時間も進まないので、スリープを含まない時計の値を使う
    public var uptime: TimeInterval
    public var processes: [ProcessSample]

    public init(uptime: TimeInterval, processes: [ProcessSample]) {
        self.uptime = uptime
        self.processes = processes
    }
}

/// プロセス名ごとの CPU 使用率
public struct ProcessLoad: Equatable, Sendable {
    public var name: String
    /// 1コアを使い切ると 100
    public var cpuPercent: Double

    public init(name: String, cpuPercent: Double) {
        self.name = name
        self.cpuPercent = cpuPercent
    }
}

/// 2回の測定の間の負荷
public struct LoadInterval: Equatable, Sendable {
    /// 測定の間の長さ（秒、スリープ中を除く）
    public var duration: TimeInterval
    /// 使用率の高い順。CPU を使わなかったものは含めない
    public var loads: [ProcessLoad]

    public init(duration: TimeInterval, loads: [ProcessLoad]) {
        self.duration = duration
        self.loads = loads
    }
}

/// しきい値以上の負荷が続いているプロセス
public struct SustainedLoad: Equatable, Sendable {
    public var name: String
    /// 続いている間の平均の使用率
    public var cpuPercent: Double
    /// 続いている長さ（秒、スリープ中を除く）
    public var duration: TimeInterval

    public init(name: String, cpuPercent: Double, duration: TimeInterval) {
        self.name = name
        self.cpuPercent = cpuPercent
        self.duration = duration
    }
}

public enum ProcessLoadCalculator {
    /// ps の %CPU は減衰する平均でその時点の様子しかわからないので、CPU 時間の合計の差から測定の間の使用率を出す。
    /// 測定の間に起動して終わったプロセスの分は数えられない
    public static func interval(from previous: ProcessSnapshot, to current: ProcessSnapshot) -> LoadInterval {
        let duration = current.uptime - previous.uptime
        guard duration > 0 else { return LoadInterval(duration: 0, loads: []) }

        // 番号は使い回されるので、実行ファイルも合わせて同じプロセスかを見分ける
        var previousCPUSeconds: [ProcessKey: Double] = [:]
        for process in previous.processes {
            previousCPUSeconds[ProcessKey(process)] = process.cpuSeconds
        }

        var usedSeconds: [String: Double] = [:]
        for process in current.processes {
            // 前回いなかったプロセスは前回の測定のあとに起動したので、CPU 時間はすべてこの間に使ったもの
            let delta = process.cpuSeconds - (previousCPUSeconds[ProcessKey(process)] ?? 0)
            if delta > 0 {
                usedSeconds[process.name, default: 0] += delta
            }
        }

        let loads = usedSeconds
            .map { ProcessLoad(name: $0.key, cpuPercent: $0.value / duration * 100) }
            .sorted { $0.cpuPercent > $1.cpuPercent }
        return LoadInterval(duration: duration, loads: loads)
    }

    private struct ProcessKey: Hashable {
        var pid: Int32
        var executablePath: String

        init(_ sample: ProcessSample) {
            pid = sample.pid
            executablePath = sample.executablePath
        }
    }
}

public enum SustainedLoadDetector {
    /// 最新の測定から遡って、thresholdPercent 以上の測定が合わせて minimumDuration 以上続いているものを返す。
    /// history は古い順。結果は平均の使用率の高い順
    public static func detect(history: [LoadInterval], thresholdPercent: Double, minimumDuration: TimeInterval) -> [SustainedLoad] {
        guard let latest = history.last else { return [] }

        var result: [SustainedLoad] = []
        for load in latest.loads where load.cpuPercent >= thresholdPercent {
            var duration: TimeInterval = 0
            var cpuSeconds: Double = 0
            for interval in history.reversed() {
                guard let percent = interval.loads.first(where: { $0.name == load.name })?.cpuPercent,
                      percent >= thresholdPercent
                else { break }
                duration += interval.duration
                cpuSeconds += percent / 100 * interval.duration
            }
            if duration >= minimumDuration {
                result.append(SustainedLoad(name: load.name, cpuPercent: cpuSeconds / duration * 100, duration: duration))
            }
        }
        return result.sorted { $0.cpuPercent > $1.cpuPercent }
    }
}

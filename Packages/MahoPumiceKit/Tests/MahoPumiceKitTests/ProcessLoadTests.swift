import Testing
@testable import MahoPumiceKit

@Suite("ProcessLoadCalculator")
struct ProcessLoadCalculatorTests {
    func sample(_ pid: Int32, _ cpuSeconds: Double, _ path: String) -> ProcessSample {
        ProcessSample(pid: pid, cpuSeconds: cpuSeconds, executablePath: path)
    }

    @Test("CPU 時間の増えた分を測定の間の長さで割る（1コアを使い切ると100%）")
    func percentFromCPUTimeDelta() {
        let previous = ProcessSnapshot(uptime: 1_000, processes: [sample(1, 100, "/usr/libexec/mds")])
        let current = ProcessSnapshot(uptime: 1_300, processes: [sample(1, 130, "/usr/libexec/mds")])

        let interval = ProcessLoadCalculator.interval(from: previous, to: current)

        #expect(interval.duration == 300)
        #expect(interval.loads.map(\.name) == ["mds"])
        #expect(isClose(interval.loads.first?.cpuPercent, 10))
    }

    @Test("同じ名前のプロセスは合計し、使用率の高い順に並べる")
    func sumsByNameAndSorts() {
        let previous = ProcessSnapshot(uptime: 0, processes: [
            sample(1, 10, "/a/mdworker_shared"),
            sample(2, 10, "/a/mdworker_shared"),
            sample(3, 10, "/a/bird"),
        ])
        let current = ProcessSnapshot(uptime: 100, processes: [
            sample(1, 15, "/a/mdworker_shared"),
            sample(2, 20, "/a/mdworker_shared"),
            sample(3, 30, "/a/bird"),
        ])

        let loads = ProcessLoadCalculator.interval(from: previous, to: current).loads

        #expect(loads.map(\.name) == ["bird", "mdworker_shared"])
        #expect(isClose(loads[0].cpuPercent, 20))
        #expect(isClose(loads[1].cpuPercent, 15))
    }

    @Test("前回の測定のあとに起動したプロセスは、CPU 時間をすべてこの間の分として数える")
    func newProcessCountsWholeCPUTime() {
        let previous = ProcessSnapshot(uptime: 0, processes: [])
        let current = ProcessSnapshot(uptime: 100, processes: [sample(5, 8, "/a/mdworker_shared")])

        let loads = ProcessLoadCalculator.interval(from: previous, to: current).loads

        #expect(isClose(loads.first?.cpuPercent, 8))
    }

    @Test("番号が同じでも実行ファイルが違えば、別のプロセスとして数える")
    func reusedPIDIsTreatedAsNewProcess() {
        let previous = ProcessSnapshot(uptime: 0, processes: [sample(5, 50, "/a/bird")])
        let current = ProcessSnapshot(uptime: 100, processes: [sample(5, 3, "/a/mds")])

        let loads = ProcessLoadCalculator.interval(from: previous, to: current).loads

        #expect(loads.map(\.name) == ["mds"])
        #expect(isClose(loads.first?.cpuPercent, 3))
    }

    @Test("CPU を使わなかったものは含めない")
    func idleProcessesAreOmitted() {
        let previous = ProcessSnapshot(uptime: 0, processes: [sample(1, 10, "/a/bird")])
        let current = ProcessSnapshot(uptime: 100, processes: [sample(1, 10, "/a/bird")])

        #expect(ProcessLoadCalculator.interval(from: previous, to: current).loads.isEmpty)
    }
}

@Suite("SustainedLoadDetector")
struct SustainedLoadDetectorTests {
    func interval(_ duration: Double, _ loads: [String: Double]) -> LoadInterval {
        LoadInterval(duration: duration, loads: loads.map { ProcessLoad(name: $0.key, cpuPercent: $0.value) })
    }

    func detect(_ history: [LoadInterval]) -> [SustainedLoad] {
        SustainedLoadDetector.detect(history: history, thresholdPercent: 20, minimumDuration: 600)
    }

    @Test("しきい値以上が決めた長さ続いたら、続いた間の平均と長さを返す")
    func reportsSustainedLoad() {
        let result = detect([
            interval(300, ["mediaanalysisd": 30]),
            interval(300, ["mediaanalysisd": 20]),
        ])

        #expect(result.map(\.name) == ["mediaanalysisd"])
        #expect(isClose(result.first?.cpuPercent, 25))
        #expect(result.first?.duration == 600)
    }

    @Test("高くなってから決めた長さに届いていなければ返さない")
    func ignoresShortSpike() {
        let result = detect([
            interval(300, ["mds": 5]),
            interval(300, ["mds": 80]),
        ])

        #expect(result.isEmpty)
    }

    @Test("直近の測定で下がっていれば、それまで続いていても返さない")
    func ignoresLoadThatHasEnded() {
        let result = detect([
            interval(300, ["mds": 50]),
            interval(300, ["mds": 50]),
            interval(300, ["mds": 3]),
        ])

        #expect(result.isEmpty)
    }

    @Test("途中の測定に出てこなければ、そこで途切れたとみなす")
    func missingIntervalBreaksRun() {
        let result = detect([
            interval(300, ["bird": 40]),
            interval(300, [:]),
            interval(300, ["bird": 40]),
        ])

        #expect(result.isEmpty)
    }

    @Test("スリープで測定の間が延びても、1回で決めた長さに届けば返す")
    func singleLongIntervalCounts() {
        let result = detect([interval(700, ["corespotlightd": 22])])

        #expect(result.map(\.name) == ["corespotlightd"])
    }

    @Test("複数あれば平均の使用率の高い順に並べる")
    func sortsByPercent() {
        let result = detect([
            interval(600, ["bird": 25, "mds": 60]),
        ])

        #expect(result.map(\.name) == ["mds", "bird"])
    }
}

private func isClose(_ value: Double?, _ expected: Double) -> Bool {
    guard let value else { return false }
    return abs(value - expected) < 0.001
}

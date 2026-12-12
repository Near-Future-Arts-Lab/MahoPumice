import Foundation
import MahoPumiceKit
import Testing

@Suite("負荷と空き容量の通知")
@MainActor
struct DiskSpaceAlertTests {
    private let suite = "MahoPumiceTests.\(UUID())"
    private let notifier = TestNotifier()
    private let start = Date(timeIntervalSince1970: 1000)

    @Test("空き容量が5分以上少ないときに1回通知し、再起動しても回復まで再通知しない")
    func lowSpace() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let alerts = DiskSpaceAlerts(defaults: defaults, notifier: notifier)
        await alerts.check(free: 1)
        await alerts.configure(10, free: 1)
        #expect(alerts.threshold == 0)
        notifier.allowed = true
        await alerts.configure(10, free: 9)
        for i in 0...4 {
            await alerts.check(free: 9, at: start.addingTimeInterval(Double(i * 60)))
        }
        #expect(notifier.sent.isEmpty)
        await alerts.check(free: 9, at: start.addingTimeInterval(300))
        let next = DiskSpaceAlerts(defaults: defaults, notifier: notifier)
        for i in 6...12 {
            await next.check(free: 8, at: start.addingTimeInterval(Double(i * 60)))
        }
        #expect(notifier.sent == ["low-disk-space"])
        await next.check(free: 10_000_000_000)
        await next.check(free: 7, at: start)
        await next.check(free: nil, at: start.addingTimeInterval(30))
        for i in 1...6 {
            await next.check(free: 7, at: start.addingTimeInterval(Double(i * 60)))
        }
        await next.configure(0, free: 6)
        await next.check(free: 5)
        #expect(notifier.sent == ["low-disk-space", "low-disk-space"])
    }

    @Test("瞬間的な高負荷と計測の中断は通知せず、同時に続いた異常をまとめて通知する")
    func sustained() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = HealthMonitor(defaults: defaults, notifier: notifier)
        await monitor.configure(true)
        #expect(!monitor.enabled && monitor.error != nil)
        notifier.allowed = true
        await monitor.configure(true)
        #expect(HealthMonitor(defaults: defaults, notifier: notifier).enabled)
        func record(_ minute: Int, high: Bool, interrupted: Bool = false) async {
            await monitor.record(HealthSnapshot(
                date: start.addingTimeInterval(Double(minute * 60)), interval: 60, cpuPercent: high ? 90 : 89,
                io: high ? .init(read: 60_000_000, write: 40_000_000) : nil, usedMemory: 100,
                pressure: high ? .warning : .unknown, space: nil, thermal: high ? .serious : .fair, interrupted: interrupted
            ))
        }
        await record(0, high: true)
        await record(1, high: false)
        await record(2, high: true)
        for i in 4...8 { await record(i, high: true) }
        #expect(notifier.sent.isEmpty)
        await record(9, high: true, interrupted: true)
        #expect(notifier.sent.isEmpty)
        for i in 10...16 { await record(i, high: true) }
        #expect(monitor.sustained == Set(HealthIssue.allCases))
        #expect(notifier.sent == ["sustained-load"])
        await record(17, high: false)
        #expect(monitor.sustained.isEmpty)
        for i in 18...23 { await record(i, high: true) }
        #expect(notifier.sent.count == 2)
        await monitor.configure(false)
        await record(24, high: false)
        for i in 25...31 { await record(i, high: true) }
        #expect(notifier.sent.count == 2)
    }

    @Test("常駐プロセスの継続判定を利用し、通知失敗時には次回再試行する")
    func processLoad() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = HealthMonitor(defaults: defaults, notifier: notifier)
        let interval = LoadInterval(duration: 300, loads: [.init(name: "mds", cpuPercent: 30)])
        let high = ProcessLoadState.measured(latest: interval, sustained: [.init(name: "mds", cpuPercent: 30, duration: 600)])
        await monitor.recordProcesses(high)
        notifier.allowed = true
        await monitor.configure(true)
        await monitor.recordProcesses(.measured(latest: interval, sustained: []))
        #expect(notifier.sent.isEmpty)
        notifier.failing = true
        await monitor.recordProcesses(high)
        #expect(monitor.error != nil)
        notifier.failing = false
        await monitor.recordProcesses(high)
        await monitor.recordProcesses(high)
        #expect(monitor.error == nil)
        #expect(notifier.sent == ["sustained-processes"])
    }

    @Test("CPU・I/O は区間差分を使い、デバイスの入れ替えやカウンタのリセットをゼロ扱いしない")
    func rates() {
        let cpu = HealthCounters.CPU(user: 120, system: 30, idle: 30, nice: 0)
        #expect(cpu.percent(since: .init(user: 100, system: 20, idle: 20, nice: 0)) == 75)
        #expect(cpu.percent(since: cpu) == nil)
        let sample = HealthCounters(date: start, uptime: 12, cpu: cpu, disks: [1: .init(read: 30, write: 120)])
        var before = HealthCounters(date: start, uptime: 10, cpu: nil, disks: [1: .init(read: 20, write: 100)])
        #expect(sample.rate(since: before) == .init(read: 5, write: 10))
        before = HealthCounters(date: start, uptime: 10, cpu: nil, disks: [2: .init(read: 20, write: 100)])
        #expect(sample.rate(since: before) == nil)
        before = HealthCounters(date: start, uptime: 10, cpu: nil, disks: [1: .init(read: 31, write: 100)])
        #expect(sample.rate(since: before) == nil)
    }
}

@MainActor
private final class TestNotifier: SystemNotifying {
    var allowed = false
    var failing = false
    var sent: [String] = []
    func requestPermission() async throws -> Bool { allowed }
    func notify(id: String, title: String, body: String) async throws {
        if failing { throw CocoaError(.fileWriteUnknown) }
        sent.append(id)
    }
}

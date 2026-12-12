import Foundation
import Testing

@Suite("空き容量の通知")
@MainActor
struct DiskSpaceAlertTests {
    @Test("同意前は通知せず、低容量が続く間は再起動を挟んでも1回だけ通知する")
    func lowSpace() async throws {
        let suite = "MahoPumiceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notifier = TestNotifier()
        let alerts = DiskSpaceAlerts(defaults: defaults, notifier: notifier)
        await alerts.check(free: 1)
        await alerts.configure(10, free: 1)
        #expect(alerts.threshold == 0)
        #expect(notifier.sent.isEmpty)
        notifier.allowed = true
        await alerts.configure(10, free: 9)
        let next = DiskSpaceAlerts(defaults: defaults, notifier: notifier)
        await next.check(free: 8)
        #expect(notifier.sent == [9])
        await next.check(free: 10_000_000_000)
        await next.check(free: 7)
        await next.configure(0, free: 6)
        await next.check(free: 5)
        #expect(notifier.sent == [9, 7])
    }
}

@MainActor
private final class TestNotifier: DiskSpaceNotifying {
    var allowed = false
    var sent: [Int64] = []
    func requestPermission() async throws -> Bool { allowed }
    func notify(free: Int64) async throws { sent.append(free) }
}

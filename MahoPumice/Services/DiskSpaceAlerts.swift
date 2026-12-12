import Foundation
import Observation
import UserNotifications

@MainActor
protocol SystemNotifying {
    func requestPermission() async throws -> Bool
    func notify(id: String, title: String, body: String) async throws
}

struct SystemNotifier: SystemNotifying {
    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    func notify(id: String, title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}

@Observable
@MainActor
final class DiskSpaceAlerts {
    static let choices = [10, 20, 50, 100]
    private let defaults: UserDefaults
    private let notifier: any SystemNotifying
    @ObservationIgnored private var low = SustainedCondition()
    private let thresholdKey = "lowSpaceThresholdGB"
    private let warnedKey = "hasWarnedAboutLowSpace"
    private(set) var threshold: Int
    private(set) var requesting = false
    private(set) var error: String?

    init(defaults: UserDefaults = .standard, notifier: any SystemNotifying = SystemNotifier()) {
        self.defaults = defaults
        self.notifier = notifier
        let saved = defaults.integer(forKey: thresholdKey)
        threshold = Self.choices.contains(saved) ? saved : 0
    }

    func configure(_ value: Int, free: Int64?) async {
        guard !requesting, value != threshold, value == 0 || Self.choices.contains(value) else { return }
        requesting = true
        defer { requesting = false }
        error = nil
        do {
            if value > 0 {
                guard try await notifier.requestPermission() else {
                    disable()
                    error = "システム設定の「通知」で MahoPumice の通知を許可してください。"
                    return
                }
            }
            defaults.set(false, forKey: warnedKey)
            low = SustainedCondition()
            threshold = value
            defaults.set(value, forKey: thresholdKey)
            if let free { await check(free: free) }
        } catch {
            self.error = "通知を設定できませんでした。\(error.localizedDescription)"
        }
    }

    private func disable() {
        threshold = 0
        defaults.set(0, forKey: thresholdKey)
        defaults.set(false, forKey: warnedKey)
    }

    func check(free: Int64?, at date: Date = Date(), interrupted: Bool = false) async {
        if interrupted { low = SustainedCondition() }
        guard threshold > 0 else { return }
        guard let free else {
            low = SustainedCondition()
            return
        }
        guard free < Int64(threshold) * 1_000_000_000 else {
            low = SustainedCondition()
            if defaults.bool(forKey: warnedKey) { defaults.set(false, forKey: warnedKey) }
            return
        }
        // アプリを再起動しても空き容量が回復するまでは再通知しない。
        guard !defaults.bool(forKey: warnedKey), low.update(true, at: date) else { return }
        defaults.set(true, forKey: warnedKey)
        do {
            let size = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            try await notifier.notify(id: "low-disk-space", title: "ディスクの空き容量が少ない状態が5分以上続いています",
                                      body: "ホームのあるディスクの空きは \(size) です。メニューの「ディスク使用量」で内訳を確認できます。")
            error = nil
        } catch {
            defaults.set(false, forKey: warnedKey)
            self.error = "通知を送れませんでした。\(error.localizedDescription)"
        }
    }
}

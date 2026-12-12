import Foundation
import Observation
import UserNotifications

@MainActor
protocol DiskSpaceNotifying {
    func requestPermission() async throws -> Bool
    func notify(free: Int64) async throws
}

struct DiskSpaceNotifier: DiskSpaceNotifying {
    func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    func notify(free: Int64) async throws {
        let content = UNMutableNotificationContent()
        content.title = "ディスクの空き容量が少なくなっています"
        let size = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
        content.body = "ホームのあるディスクの空きは \(size) です。メニューの「ディスク使用量」で内訳を確認できます。"
        let request = UNNotificationRequest(identifier: "low-disk-space", content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }
}

@Observable
@MainActor
final class DiskSpaceAlerts {
    static let choices = [10, 20, 50, 100]
    private let defaults: UserDefaults
    private let notifier: any DiskSpaceNotifying
    private let thresholdKey = "lowSpaceThresholdGB"
    private let warnedKey = "hasWarnedAboutLowSpace"
    private(set) var threshold: Int
    private(set) var requesting = false
    private(set) var error: String?

    init(defaults: UserDefaults = .standard, notifier: any DiskSpaceNotifying = DiskSpaceNotifier()) {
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
                    error = "システム設定の「通知」で Maho Pumice の通知を許可してください。"
                    return
                }
            }
            defaults.set(false, forKey: warnedKey)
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

    func check(free: Int64) async {
        guard threshold > 0 else { return }
        guard free < Int64(threshold) * 1_000_000_000 else {
            if defaults.bool(forKey: warnedKey) { defaults.set(false, forKey: warnedKey) }
            return
        }
        // アプリを再起動しても空き容量が回復するまでは再通知しない。
        guard !defaults.bool(forKey: warnedKey) else { return }
        defaults.set(true, forKey: warnedKey)
        do {
            try await notifier.notify(free: free)
            error = nil
        } catch {
            defaults.set(false, forKey: warnedKey)
            self.error = "通知を送れませんでした。\(error.localizedDescription)"
        }
    }
}

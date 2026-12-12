import AppKit
import Foundation
import MahoPumiceKit

/// 決まった間隔での探索と、スリープ復帰時の呼び出し
@MainActor
final class ScanScheduler {
    private var activity: NSBackgroundActivityScheduler?
    private var wakeObserver: NSObjectProtocol?

    /// 省電力に合わせて macOS が実行時刻を調整する NSBackgroundActivityScheduler で間隔実行する
    func start(intervalMinutes: Int, onTick: @escaping @MainActor () async -> Void) {
        stop()
        let scheduler = NSBackgroundActivityScheduler(identifier: HelperConstants.appBundleIdentifier + ".scan")
        scheduler.repeats = true
        scheduler.interval = TimeInterval(intervalMinutes * 60)
        scheduler.tolerance = scheduler.interval * 0.1
        scheduler.qualityOfService = .utility
        scheduler.schedule { completion in
            Task { @MainActor in
                await onTick()
                completion(.finished)
            }
        }
        activity = scheduler
    }

    func stop() {
        activity?.invalidate()
        activity = nil
    }

    func observeWake(_ handler: @escaping @MainActor () -> Void) {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}

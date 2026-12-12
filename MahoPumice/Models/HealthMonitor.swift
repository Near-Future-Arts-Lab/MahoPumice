import Foundation
import Observation

/// 単発のピーク、スリープや計測失敗を挟んだ区間は継続扱いにしない。
struct SustainedCondition {
    private var first: Date?
    private var last: Date?

    mutating func update(_ high: Bool, at date: Date) -> Bool {
        guard high else {
            self = Self()
            return false
        }
        if let last, (0...90).contains(date.timeIntervalSince(last)), let first {
            self.last = date
            return date.timeIntervalSince(first) >= 300
        }
        first = date
        last = date
        return false
    }
}

enum HealthIssue: String, CaseIterable {
    case cpu = "CPU 使用率が高い"
    case memory = "メモリが圧迫されている"
    case io = "ディスクの読み書きが多い"
    case thermal = "熱状態が深刻"

    func detected(in snapshot: HealthSnapshot) -> Bool {
        switch self {
        case .cpu: snapshot.cpuPercent.map { $0 >= 90 } ?? false
        case .memory: snapshot.pressure.isHigh
        case .io: snapshot.io.map { $0.read + $0.write >= 100_000_000 } ?? false
        case .thermal: snapshot.thermal == .serious || snapshot.thermal == .critical
        }
    }
}

@MainActor
@Observable
final class HealthMonitor {
    private(set) var latest: HealthSnapshot?
    private(set) var sustained: Set<HealthIssue> = []
    private(set) var enabled: Bool
    private(set) var requesting = false
    private(set) var refreshing = false
    private(set) var error: String?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var conditions: [HealthIssue: SustainedCondition] = [:]
    @ObservationIgnored private var notified: Set<HealthIssue> = []
    @ObservationIgnored private var notifiedProcesses: Set<String> = []
    private let defaults: UserDefaults
    private let notifier: any SystemNotifying
    private let key = "notifySustainedLoad"

    init(defaults: UserDefaults = .standard, notifier: any SystemNotifying = SystemNotifier()) {
        self.defaults = defaults
        self.notifier = notifier
        enabled = defaults.bool(forKey: key)
    }

    func start(disk: DiskUsageModel) {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            var previous: HealthCounters?
            while !Task.isCancelled, self != nil {
                let (snapshot, end) = await HealthSampler.measure(since: previous)
                previous = end
                disk.updateSpace(snapshot.space, interrupted: snapshot.interrupted)
                await self?.record(snapshot)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        latest = await HealthSampler.measure().0
        refreshing = false
    }

    func configure(_ value: Bool) async {
        guard !requesting, enabled != value else { return }
        requesting = true
        defer { requesting = false }
        error = nil
        do {
            if value {
                guard try await notifier.requestPermission() else {
                    error = "システム設定の「通知」で MahoPumice の通知を許可してください。"
                    return
                }
            }
            enabled = value
            defaults.set(value, forKey: key)
            notified.removeAll()
            notifiedProcesses.removeAll()
        } catch {
            self.error = "通知を設定できませんでした。\(error.localizedDescription)"
        }
    }

    // 通知判定には定期計測だけを使う。手動計測を繰り返しても区間を伸ばさない。
    func record(_ snapshot: HealthSnapshot) async {
        latest = snapshot
        if snapshot.interrupted { conditions.removeAll() }
        let ongoing = HealthIssue.allCases.filter { issue in
            conditions[issue, default: SustainedCondition()].update(issue.detected(in: snapshot), at: snapshot.date)
        }
        sustained = Set(ongoing)
        notified.formIntersection(sustained)
        let new = ongoing.filter { !notified.contains($0) }
        guard enabled, !new.isEmpty else { return }
        let body = new.map(\.rawValue).joined(separator: "、")
        if await send("sustained-load", "負荷が5分以上続いています", body) {
            notified.formUnion(new)
        }
    }

    func recordProcesses(_ state: ProcessLoadState) async {
        guard case .measured(_, let loads) = state else {
            notifiedProcesses.removeAll()
            return
        }
        let names = loads.map(\.name)
        notifiedProcesses.formIntersection(names)
        let new = names.filter { !notifiedProcesses.contains($0) }
        guard enabled, !new.isEmpty else { return }
        if await send("sustained-processes", "常駐プロセスの CPU 負荷が10分以上続いています",
                      new.joined(separator: "、")) {
            notifiedProcesses.formUnion(new)
        }
    }

    private func send(_ id: String, _ title: String, _ message: String) async -> Bool {
        do {
            try await notifier.notify(id: id, title: title, body: message + "。メニューの「総合診断」で確認できます。")
            error = nil
            return true
        } catch {
            self.error = "通知を送れませんでした。\(error.localizedDescription)"
            return false
        }
    }
}

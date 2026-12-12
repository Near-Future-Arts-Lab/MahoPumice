import Foundation
import Observation

@MainActor
@Observable
final class MemoryMonitor {
    private(set) var latest: MemorySnapshot?
    private(set) var history = MemoryHistory()
    private(set) var isBusy = false
    private(set) var error: String?
    private let store: MemoryHistoryStore
    private let sampler: @Sendable (MemoryPressure?) throws -> MemorySnapshot
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var source: DispatchSourceMemoryPressure?
    @ObservationIgnored private var pending: [MemoryPressure] = []
    @ObservationIgnored private var restored = false

    init(store: MemoryHistoryStore,
         sampler: @escaping @Sendable (MemoryPressure?) throws -> MemorySnapshot = MemorySampler.sample) {
        self.store = store
        self.sampler = sampler
    }

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        self.source = source
        source.setEventHandler { [weak self] in
            guard let self, let flags = self.source?.data else { return }
            let event: MemoryPressure = flags.contains(.critical) ? .critical :
                flags.contains(.warning) ? .warning : .normal
            Task { await self.refresh(event: event) }
        }
        source.activate()
        timer = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func refresh(event: MemoryPressure? = nil) async {
        if let event {
            // 計測・保存中でも注意→危険→回復の順序を保つ。同じ通知の連続では再計測しない。
            if pending.last != event, pending.count < 4 { pending.append(event) }
        }
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        if !restored {
            do { history = try await store.load() }
            catch { self.error = "履歴を読み込めません。\(error.localizedDescription)" }
            restored = true
        }
        if event == nil { await measure(nil) }
        await drainEvents()
    }

    private func drainEvents() async {
        while !pending.isEmpty {
            let event = pending.removeFirst()
            if event != latest?.pressure { await measure(event) }
        }
    }

    private func measure(_ event: MemoryPressure?) async {
        let sampler = sampler
        let snapshot: MemorySnapshot
        do {
            snapshot = try await Task.detached(priority: .utility) { try sampler(event) }.value
        } catch {
            self.error = "計測できません。\(error.localizedDescription)"
            return
        }
        latest = snapshot
        if history.append(snapshot) {
            do { try await store.save(history) }
            catch { self.error = "履歴を保存できません。\(error.localizedDescription)" }
        }
    }

    func clear() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await store.clear()
            history = MemoryHistory()
            error = nil
        } catch {
            self.error = "履歴を消去できません。\(error.localizedDescription)"
        }
        await drainEvents()
    }
}

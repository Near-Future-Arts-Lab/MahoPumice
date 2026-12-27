import AppKit
import Foundation
import MahoPumiceKit
import Observation
import os
import ServiceManagement

@Observable
@MainActor
final class AppModel {
    let disk: DiskUsageModel
    let memory: MemoryMonitor
    let health = HealthMonitor()
    let development = DevelopmentModel()
    let session: WorkSession
    private(set) var data: AppData
    private(set) var isScanning = false
    private(set) var isCleaningUp = false
    private var pendingSyncs = 0
    var canCleanUp: Bool { !isScanning && !isUpdatingSystemExclusions && !isCleaningUp && pendingSyncs == 0 }
    /// 存在するのに読めなかった探す場所
    private(set) var unreadableRoots: [String] = []
    /// 直近の操作で起きたエラー（画面に出す）
    private(set) var errors: [String] = []
    private(set) var spotlightState: SpotlightState = .off
    /// root 権限が必要な機能をオフに戻せなかった理由
    private(set) var privilegedFeaturesError: String?
    /// 直前にオフに戻したとき、ほかのユーザーのために補助プログラムの登録を残したか
    private(set) var keepsHelperRegistration = false
    private(set) var loginItemError: String?
    private(set) var isLoginItemEnabled = false
    private(set) var processLoad: ProcessLoadState = .measuring
    /// システム設定などで入れた除外。補助プログラムが使えないときは空
    private(set) var systemExclusions: [SystemExclusionEntry] = []
    /// システム設定の除外を読んでいる、または外している途中
    private(set) var isUpdatingSystemExclusions = false

    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let scheduler = ScanScheduler()
    @ObservationIgnored private let loadMonitor = ProcessLoadMonitor()
    @ObservationIgnored private let spotlight: any SpotlightServicing
    @ObservationIgnored private let backup: any BackupExclusionManaging
    @ObservationIgnored private let homeDirectory = NSHomeDirectory()
    @ObservationIgnored private let logger = Logger(subsystem: HelperConstants.appBundleIdentifier, category: "model")

    init(
        store: StateStore = StateStore(),
        spotlight: any SpotlightServicing = SpotlightService(),
        backup: any BackupExclusionManaging = BackupExclusion()
    ) {
        self.store = store
        session = WorkSession(file: store.workPresets, development: development)
        disk = DiskUsageModel(store: store.diskReports)
        memory = MemoryMonitor(store: store.memoryHistory)
        self.spotlight = spotlight
        self.backup = backup
        data = store.load()
        isLoginItemEnabled = SMAppService.mainApp.status == .enabled
        if data.privilegedFeaturesEnabled == nil {
            // オン/オフの項目がない版からの更新。登録が失われていても、管理中の除外が残っていれば後始末できるようオンにする
            data.privilegedFeaturesEnabled = spotlight.isRegistered || data.hasManagedSpotlightExclusions == true
            persist()
        }
        if isPrivilegedFeaturesEnabled { spotlightState = .notRegistered }
    }

    // MARK: - 起動と定期実行

    func start() {
        Task { await disk.restore() }
        health.start(disk: disk)
        memory.start()
        scheduler.observeWake { [weak self] in
            guard let self else { return }
            // スリープ中に予定時刻を過ぎていたら、すぐ探す
            if !data.isPaused, isOverdue {
                Task {
                    guard !self.data.isPaused else { return }
                    await self.scanNow()
                }
            }
        }
        reschedule()
        // 負荷の測定は読むだけなので、自動実行を止めているときも続ける
        loadMonitor.start { [weak self] state in
            self?.processLoad = state
            await self?.health.recordProcesses(state)
        }
        Task {
            await refreshSpotlightState()
            if !data.isPaused {
                await scanNow()
            }
        }
    }

    private var isOverdue: Bool {
        guard let last = data.lastScanAt else { return true }
        return Date().timeIntervalSince(last) >= TimeInterval(data.settings.intervalMinutes * 60)
    }

    private func reschedule() {
        guard !data.isPaused else {
            scheduler.stop()
            return
        }
        scheduler.start(intervalMinutes: data.settings.intervalMinutes) { [weak self] in
            guard let self, !self.data.isPaused else { return }
            await self.scanNow()
        }
    }

    func scanDisk(_ url: URL) {
        let paths = Set(data.records.map(\.path)).union(systemExclusions.map(\.path))
        disk.scan(url, tracking: paths)
    }

    // MARK: - 探索

    func scanNow(releasingLegacyPaths: [String] = []) async {
        guard !isScanning, !isCleaningUp else { return }
        isScanning = true
        defer { isScanning = false }

        let settings = data.settings
        let records = data.records
        let ignored = data.ignored
        let homeDirectory = homeDirectory
        let backup = backup
        let outcome = await Task.detached(priority: .utility) {
            ScanPipeline.run(settings: settings, records: records, ignored: ignored, homeDirectory: homeDirectory, backup: backup)
        }.value

        data.records = outcome.records
        data.ignored = outcome.ignored
        data.lastScanAt = Date()
        data.lastScanNewCount = outcome.newCount
        unreadableRoots = outcome.unreadableRoots
        errors = outcome.failures
        persist()
        await syncSpotlight(releasingLegacyPaths: releasingLegacyPaths)
    }

    // MARK: - 一覧の操作

    /// Time Machine と Spotlight の両方から外し、自動では除外し直さないようにする
    func unexclude(_ record: ExclusionRecord) async {
        guard !isCleaningUp, !isScanning else { return }
        do {
            try backup.setExcluded(record.path, false)
        } catch {
            errors = ["\(record.path) の除外を外せませんでした: \(error.localizedDescription)"]
            return
        }
        data.records.removeAll { $0.path == record.path }
        // 名前のルールで見つかるものだけ「除外しない」一覧に入れる（手動で足しただけのものは不要）
        if data.settings.folderNames.contains(record.name), !data.ignored.contains(where: { $0.path == record.path }) {
            data.ignored.append(IgnoredFolder(path: record.path, ignoredAt: Date()))
        }
        errors = []
        persist()
        await syncSpotlight(releasingLegacyPaths: record.isSpotlightTarget ? [record.path] : [])
    }

    func addManual(_ urls: [URL]) async {
        guard !isCleaningUp, !isScanning else { return }
        var failures: [String] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            let previous = data.records.first { $0.path == path }
            do {
                let record = try excludeFromBackup(path, kind: .manual, previous: previous)
                data.ignored.removeAll { $0.path == path }
                data.records.removeAll { $0.path == path }
                data.records.append(record)
            } catch {
                failures.append("\(path): \(error.localizedDescription)")
            }
        }
        data.records.sort { $0.path < $1.path }
        errors = failures
        persist()
        await syncSpotlight()
    }

    /// 他の方法で付けられた印は、手動追加や「元に戻す」の後もアプリの解除対象にしない。
    private func excludeFromBackup(_ path: String, kind: ExclusionKind, previous: ExclusionRecord? = nil) throws -> ExclusionRecord {
        if try backup.readExclusion(path) {
            let owned = previous.map { $0.kind != .existing } ?? false
            return ExclusionRecord(path: path, kind: owned ? kind : .existing, excludedAt: previous?.excludedAt ?? Date())
        }
        try backup.setExcluded(path, true)
        return ExclusionRecord(path: path, kind: kind, excludedAt: Date())
    }

    /// 「除外しない」一覧から外して、すぐ除外し直す
    func restore(_ folder: IgnoredFolder) async {
        guard !isCleaningUp, !isScanning, data.ignored.contains(folder) else { return }
        if FileManager.default.fileExists(atPath: folder.path) {
            do {
                let record = try excludeFromBackup(folder.path, kind: .auto)
                data.records.append(record)
                data.records.sort { $0.path < $1.path }
                errors = []
            } catch {
                errors = ["\(folder.path) を除外できませんでした: \(error.localizedDescription)"]
                return
            }
        }
        data.ignored.removeAll { $0.path == folder.path }
        persist()
        await syncSpotlight()
    }

    /// アプリを捨てる前の後始末。アプリが付けた除外を外し、補助プログラムの登録も外して、自動実行を止める
    func removeAllExclusions() async {
        guard canCleanUp else { return }
        isCleaningUp = true
        defer { isCleaningUp = false }
        data.isPaused = true
        reschedule()
        errors = []
        guard persist() else { return }

        // 権限が戻ってから再試行できるよう、Spotlight を解除できるまでは記録も印も残す。
        var canUnregisterHelper = false
        if isPrivilegedFeaturesEnabled {
            do {
                canUnregisterHelper = try await releaseSpotlightExclusions(allowingUnapproved: false)
            } catch {
                errors = ["\(error.localizedDescription)。権限と登録を確認してから、もう一度「すべて外す」を実行してください。"]
                return
            }
        }
        var remaining: [ExclusionRecord] = []
        for record in data.records where record.kind != .existing {
            do {
                try backup.setExcluded(record.path, false)
            } catch {
                remaining.append(record)
                errors.append("\(record.path): \(error.localizedDescription)")
            }
        }
        data.records = remaining
        guard persist(), remaining.isEmpty, isPrivilegedFeaturesEnabled else { return }
        do {
            try await turnOffPrivilegedFeatures(unregisteringHelper: canUnregisterHelper)
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    func pause() {
        guard !isScanning, !isCleaningUp, !data.isPaused else { return }
        data.isPaused = true
        guard persist() else {
            data.isPaused = false
            return
        }
        reschedule()
    }

    func resume() async {
        guard !isCleaningUp, !isScanning, data.isPaused else { return }
        data.isPaused = false
        guard persist() else {
            data.isPaused = true
            return
        }
        reschedule()
        await scanNow()
    }

    // MARK: - 設定

    func addSearchRoots(_ urls: [URL]) {
        for url in urls {
            let path = url.standardizedFileURL.path
            if !data.settings.searchRoots.contains(path) {
                data.settings.searchRoots.append(path)
            }
        }
        persist()
    }

    func removeSearchRoot(_ path: String) {
        data.settings.searchRoots.removeAll { $0 == path }
        unreadableRoots.removeAll { $0 == path }
        persist()
    }

    /// 追加できたら nil、できなければ理由を返す
    func addFolderName(_ rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "名前を入力してください" }
        if name.contains("/") { return "名前に / は使えません" }
        if data.settings.folderNames.contains(name) { return "すでに入っています" }
        data.settings.folderNames.append(name)
        persist()
        return nil
    }

    /// その名前でアプリが自動で除外したフォルダ（手動で足したものと、もとから除外されていたものは含めない）
    func autoExcludedRecords(named name: String) -> [ExclusionRecord] {
        data.records.filter { $0.kind == .auto && $0.name == name }
    }

    /// 除外名を消す。releaseExclusions が true なら、その名前で自動で除外したフォルダの除外も外す
    func removeFolderName(_ name: String, releaseExclusions: Bool) async {
        guard !isCleaningUp, !isScanning else { return }
        data.settings.folderNames.removeAll { $0 == name }
        let targets = releaseExclusions ? autoExcludedRecords(named: name) : []
        guard !targets.isEmpty else {
            persist()
            return
        }

        var failures: [String] = []
        var releasedPaths: Set<String> = []
        for record in targets {
            do {
                try backup.setExcluded(record.path, false)
                releasedPaths.insert(record.path)
            } catch {
                failures.append("\(record.path) の除外を外せませんでした: \(error.localizedDescription)")
            }
        }
        // 名前を足し直したらまた除外されるよう、「除外しない」一覧には入れない
        data.records.removeAll { releasedPaths.contains($0.path) }
        persist()
        // 外したフォルダの中の node_modules などを、次の定期実行を待たずに除外する（Spotlight の同期もここで行う）
        await scanNow(releasingLegacyPaths: Array(releasedPaths))
        errors = failures + errors
    }

    func setInterval(minutes: Int) {
        guard data.settings.intervalMinutes != minutes else { return }
        data.settings.intervalMinutes = minutes
        persist()
        reschedule()
    }

    func setLoginItem(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "ログイン時の起動を切り替えられませんでした: \(error.localizedDescription)"
        }
        isLoginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: - root 権限が必要な機能

    var isPrivilegedFeaturesEnabled: Bool { data.privilegedFeaturesEnabled == true }

    /// 案内を読んで同意を得てから呼ぶ
    func enablePrivilegedFeatures() async {
        guard !isPrivilegedFeaturesEnabled, !isCleaningUp else { return }
        privilegedFeaturesError = nil
        keepsHelperRegistration = false
        data.privilegedFeaturesEnabled = true
        guard persist() else {
            data.privilegedFeaturesEnabled = false
            privilegedFeaturesError = errors.last
            return
        }
        await registerHelper()
    }

    /// アプリが付けた Spotlight の除外と補助プログラムの登録を外す。外せなければオンのまま理由を残す
    func disablePrivilegedFeatures() async {
        guard isPrivilegedFeaturesEnabled, canCleanUp else { return }
        isCleaningUp = true
        defer { isCleaningUp = false }
        privilegedFeaturesError = nil
        do {
            let canUnregisterHelper = try await releaseSpotlightExclusions(allowingUnapproved: true)
            // 登録解除の途中で終了しても、外し終えた除外が残っている扱いにならないよう先に保存する
            guard persist() else { throw HelperClientError.helperFailed("設定を保存できませんでした") }
            try await turnOffPrivilegedFeatures(unregisteringHelper: canUnregisterHelper)
        } catch {
            privilegedFeaturesError = "オフに戻せませんでした。\(error.localizedDescription)"
        }
    }

    /// このユーザーの Spotlight の除外をすべて外し、補助プログラムの登録を解除してよいかを返す。
    /// allowingUnapproved: 許可がなくても、管理中の除外の記録がなければ外すものはないとみなす
    private func releaseSpotlightExclusions(allowingUnapproved: Bool) async throws -> Bool {
        let paths = data.records.filter(\.isSpotlightTarget).map(\.path)
        let result = await spotlight.sync(paths: [], releasingLegacyPaths: paths)
        spotlightState = result.state
        let hasManaged = data.hasManagedSpotlightExclusions == true
        switch result.state {
        case .active(managedCount: 0):
            break
        case .notRegistered where !hasManaged:
            break
        case .requiresApproval where allowingUnapproved && !hasManaged,
             .needsFullDiskAccess where allowingUnapproved && !hasManaged:
            break
        default:
            throw HelperClientError.helperFailed(result.state.syncFailure ?? "Spotlight の除外が残っています")
        }
        data.hasManagedSpotlightExclusions = false
        return result.canUnregisterHelper
    }

    private func turnOffPrivilegedFeatures(unregisteringHelper: Bool) async throws {
        if unregisteringHelper {
            do {
                try await spotlight.unregister()
            } catch {
                throw HelperClientError.helperFailed("補助プログラムの登録解除: \(error.localizedDescription)")
            }
        }
        data.privilegedFeaturesEnabled = false
        guard persist() else {
            data.privilegedFeaturesEnabled = true
            await refreshSpotlightState()
            throw HelperClientError.helperFailed("設定を保存できませんでした")
        }
        privilegedFeaturesError = nil
        keepsHelperRegistration = !unregisteringHelper && spotlight.isRegistered
        spotlightState = .off
        systemExclusions = []
    }

    // MARK: - Spotlight

    var spotlightNeedsAttention: Bool {
        switch spotlightState {
        case .off, .active: false
        case .notRegistered: data.hasManagedSpotlightExclusions == true
        case .requiresApproval, .needsFullDiskAccess, .failed: true
        }
    }

    func registerHelper() async {
        guard isPrivilegedFeaturesEnabled, !isCleaningUp else { return }
        do {
            try spotlight.register()
            errors = []
        } catch {
            // 許可待ちのときも失敗として返るが、状態は requiresApproval になるので案内はそちらで出す
            logger.info("補助プログラムの登録: \(error.localizedDescription, privacy: .public)")
        }
        await refreshSpotlightState()
        if case .active = spotlightState {
            await syncSpotlight()
        }
    }

    func refreshSpotlightState() async {
        guard isPrivilegedFeaturesEnabled else {
            spotlightState = .off
            return
        }
        let state = await spotlight.currentState()
        // 確認を待つ間にオフに戻されていたら、その結果は使わない
        spotlightState = isPrivilegedFeaturesEnabled ? state : .off
    }

    /// 補助プログラムが使える状態なら、Spotlight の除外を記録にそろえる。使えなければ状態だけ更新する
    func syncSpotlight(releasingLegacyPaths: [String] = []) async {
        guard isPrivilegedFeaturesEnabled, !isCleaningUp else { return }
        pendingSyncs += 1
        defer { pendingSyncs -= 1 }
        let paths = data.records.filter(\.isSpotlightTarget).map(\.path)
        spotlightState = await spotlight.sync(paths: paths, releasingLegacyPaths: releasingLegacyPaths).state
        if case .active(let count) = spotlightState, data.hasManagedSpotlightExclusions != (count > 0) {
            data.hasManagedSpotlightExclusions = count > 0
            persist()
        }
    }

    // MARK: - システム設定の除外

    /// 読めなかったときは、理由を errors に足す
    func refreshSystemExclusions() async {
        guard !isCleaningUp else { return }
        isUpdatingSystemExclusions = true
        defer { isUpdatingSystemExclusions = false }
        await loadSystemExclusions()
    }

    /// 選んだ除外を外す。外すと Spotlight の検索と Time Machine のバックアップの対象に戻る
    func removeSystemExclusions(_ entries: [SystemExclusionEntry]) async {
        guard isPrivilegedFeaturesEnabled, !isCleaningUp else { return }
        isUpdatingSystemExclusions = true
        defer { isUpdatingSystemExclusions = false }

        var failures: [String] = []
        let spotlightPaths = entries.filter { $0.kind == .spotlight }.map(\.path)
        let timeMachinePaths = entries.filter { $0.kind == .timeMachine }.map(\.path)
        if !spotlightPaths.isEmpty {
            do {
                failures += try await spotlight.removeSpotlightUserExclusions(spotlightPaths).failures
            } catch {
                failures.append("Spotlight の除外を外せませんでした: \(error.localizedDescription)")
            }
            // 補助プログラムが管理を引き継いだ分と、アプリ側の最新の記録を照合する。
            await syncSpotlight()
            if let message = spotlightState.syncFailure {
                failures.append("アプリの除外を再同期できませんでした。\(message)")
            }
        }
        if !timeMachinePaths.isEmpty {
            do {
                failures += try await spotlight.removeTimeMachinePathExclusions(timeMachinePaths).failures
            } catch {
                failures.append("Time Machine の除外を外せませんでした: \(error.localizedDescription)")
            }
        }
        errors = failures
        await loadSystemExclusions()
    }

    /// システム設定から入れたのと同じ除外として追加する（フォルダだけを Spotlight に渡すのは呼び出し側で行う）
    func addSystemExclusions(spotlightPaths: [String], timeMachinePaths: [String]) async {
        guard isPrivilegedFeaturesEnabled, !isCleaningUp else { return }
        isUpdatingSystemExclusions = true
        defer { isUpdatingSystemExclusions = false }

        var failures: [String] = []
        if !spotlightPaths.isEmpty {
            do {
                failures += try await spotlight.addSpotlightUserExclusions(spotlightPaths).failures
            } catch {
                failures.append("Spotlight の除外に入れられませんでした: \(error.localizedDescription)")
            }
        }
        if !timeMachinePaths.isEmpty {
            do {
                failures += try await spotlight.addTimeMachinePathExclusions(timeMachinePaths).failures
            } catch {
                failures.append("Time Machine の除外に入れられませんでした: \(error.localizedDescription)")
            }
        }
        errors = failures
        await loadSystemExclusions()
    }

    private func loadSystemExclusions() async {
        await refreshSpotlightState()
        guard case .active = spotlightState else {
            systemExclusions = []
            return
        }
        do {
            systemExclusions = SystemExclusionEntry.entries(from: try await spotlight.fetchSystemExclusions())
        } catch {
            systemExclusions = []
            errors.append("システム設定の除外を読めませんでした: \(error.localizedDescription)")
        }
    }

    // MARK: - 保存

    @discardableResult
    private func persist() -> Bool {
        do {
            try store.save(data)
            return true
        } catch {
            errors.append("設定を保存できませんでした: \(error.localizedDescription)")
            return false
        }
    }
}

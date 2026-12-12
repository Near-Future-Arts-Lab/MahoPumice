import AppKit
import Foundation
import MacMainteKit
import Observation
import os
import ServiceManagement

@Observable
@MainActor
final class AppModel {
    private(set) var data: AppData
    private(set) var isScanning = false
    /// 存在するのに読めなかった探す場所
    private(set) var unreadableRoots: [String] = []
    /// 直近の操作で起きたエラー（画面に出す）
    private(set) var errors: [String] = []
    private(set) var spotlightState: SpotlightState = .notRegistered
    private(set) var isLoginItemEnabled = false
    private(set) var processLoad: ProcessLoadState = .measuring
    /// システム設定などで入れた除外。補助プログラムが使えないときは空
    private(set) var systemExclusions: [SystemExclusionEntry] = []
    /// システム設定の除外を読んでいる、または外している途中
    private(set) var isUpdatingSystemExclusions = false

    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let scheduler = ScanScheduler()
    @ObservationIgnored private let loadMonitor = ProcessLoadMonitor()
    @ObservationIgnored private let spotlight = SpotlightService()
    @ObservationIgnored private let backup: any BackupExclusionManaging
    @ObservationIgnored private let homeDirectory = NSHomeDirectory()
    @ObservationIgnored private let logger = Logger(subsystem: "com.dtsuka.MacMainte", category: "model")

    init(
        store: StateStore = StateStore(),
        backup: any BackupExclusionManaging = BackupExclusion()
    ) {
        self.store = store
        self.backup = backup
        data = store.load()
        isLoginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: - 起動と定期実行

    func start() {
        scheduler.observeWake { [weak self] in
            guard let self else { return }
            // スリープ中に予定時刻を過ぎていたら、すぐ探す
            if !data.isPaused, isOverdue {
                Task { await self.scanNow() }
            }
        }
        reschedule()
        // 負荷の測定は読むだけなので、自動実行を止めているときも続ける
        loadMonitor.start { [weak self] state in
            self?.processLoad = state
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
            await self?.scanNow()
        }
    }

    // MARK: - 探索

    func scanNow() async {
        guard !isScanning else { return }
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
        await syncSpotlight()
    }

    // MARK: - 一覧の操作

    /// Time Machine と Spotlight の両方から外し、自動では除外し直さないようにする
    func unexclude(_ record: ExclusionRecord) async {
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
        await syncSpotlight()
    }

    func addManual(_ urls: [URL]) async {
        guard !isScanning else { return }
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
        guard !isScanning, data.ignored.contains(folder) else { return }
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
        var failures: [String] = []
        // 「既存」はアプリより前に付いていた Time Machine の除外なので残す
        for record in data.records where record.kind != .existing {
            do {
                try backup.setExcluded(record.path, false)
            } catch {
                failures.append("\(record.path): \(error.localizedDescription)")
            }
        }
        if case .active = spotlightState {
            let state = await spotlight.sync(paths: [])
            if case .failed(let message) = state {
                failures.append("Spotlight: \(message)")
            }
        }
        do {
            try await spotlight.unregister()
        } catch {
            // 未登録のときも失敗が返るので、登録されていたときだけ知らせる
            if spotlightState != .notRegistered {
                failures.append("補助プログラムの登録解除: \(error.localizedDescription)")
            }
        }
        data.records = []
        data.isPaused = true
        errors = failures
        persist()
        reschedule()
        await refreshSpotlightState()
    }

    func resume() async {
        data.isPaused = false
        persist()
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
        await scanNow()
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
            errors = []
        } catch {
            errors = ["ログイン時の起動を切り替えられませんでした: \(error.localizedDescription)"]
        }
        isLoginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Spotlight

    func registerHelper() async {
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
        spotlightState = await spotlight.currentState()
    }

    /// 補助プログラムが使える状態なら、Spotlight の除外を記録にそろえる。使えなければ状態だけ更新する
    func syncSpotlight() async {
        let paths = data.records.filter(\.isSpotlightTarget).map(\.path)
        spotlightState = await spotlight.sync(paths: paths)
    }

    // MARK: - システム設定の除外

    /// 読めなかったときは、理由を errors に足す
    func refreshSystemExclusions() async {
        isUpdatingSystemExclusions = true
        defer { isUpdatingSystemExclusions = false }
        await loadSystemExclusions()
    }

    /// 選んだ除外を外す。外すと Spotlight の検索と Time Machine のバックアップの対象に戻る
    func removeSystemExclusions(_ entries: [SystemExclusionEntry]) async {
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
            // このアプリでも除外しているものは、アプリの管理分として入れ直す
            await syncSpotlight()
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

    private func persist() {
        do {
            try store.save(data)
        } catch {
            errors.append("設定を保存できませんでした: \(error.localizedDescription)")
        }
    }
}

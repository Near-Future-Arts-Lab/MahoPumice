import AppKit
import CryptoKit
import Observation

struct WorkApp: Identifiable, Equatable {
    let pid: Int32
    let launched: Date
    let name: String
    let bundle: String
    let url: URL

    var id: String { "\(pid):\(launched.timeIntervalSinceReferenceDate.bitPattern)" }
    var presetKey: String {
        let data = Data("\(bundle)\0\(url.path)".utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    static func candidate(_ app: NSRunningApplication) -> WorkApp? {
        guard app.activationPolicy == .regular, app.isFinishedLaunching, !app.isTerminated,
              app.processIdentifier > 1, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundle = app.bundleIdentifier, bundle != Bundle.main.bundleIdentifier, bundle != "com.apple.finder",
              let url = app.bundleURL, let date = app.launchDate else { return nil }
        return WorkApp(pid: app.processIdentifier, launched: date, name: app.localizedName ?? bundle,
                       bundle: bundle, url: url)
    }

    @MainActor
    static func running() -> [WorkApp] {
        NSWorkspace.shared.runningApplications.compactMap { candidate($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    static func requestQuit(_ expected: WorkApp) -> String {
        guard let current = NSRunningApplication(processIdentifier: expected.pid), candidate(current) == expected else {
            return "対象が終了または変更されたため、終了を見送りました。"
        }
        return current.terminate() ? "通常終了を要求しました。" : "終了を要求できませんでした。"
    }
}

enum WorkTarget: Identifiable {
    case app(WorkApp)
    case development(DevelopmentItem)

    var id: String {
        switch self {
        case .app(let app): "app:\(app.id)"
        case .development(let item): "dev:\(item.id)"
        }
    }

    var presetKey: String {
        switch self {
        case .app(let app): "app:\(app.presetKey)"
        case .development(let item): "dev:\(item.presetKey)"
        }
    }

    var title: String {
        switch self {
        case .app(let app): app.name
        case .development(let item): item.title
        }
    }

    var detail: String {
        switch self {
        case .app(let app): "\(app.bundle)　PID \(app.pid)"
        case .development(let item): "\(item.kind.rawValue)　\(item.detail)"
        }
    }
}

struct WorkPreset: Codable, Identifiable {
    let name: String
    let keys: [String]
    var id: String { name }

    /// 同じアプリの複数起動などで対応が一意に決まらないときは選択しない。
    func selection(in targets: [WorkTarget]) -> Set<String> {
        let matches = Dictionary(grouping: targets, by: \.presetKey)
        return Set(keys.compactMap { key in
            guard let candidates = matches[key], candidates.count == 1 else { return nil }
            return candidates[0].id
        })
    }
}

@MainActor
@Observable
final class WorkSession {
    struct Result {
        let before: HealthSnapshot
        let after: HealthSnapshot
        let messages: [String]
    }

    let development: DevelopmentModel
    private let file: URL
    private let runningApps: @MainActor () -> [WorkApp]
    private(set) var presets: [WorkPreset] = []
    private(set) var apps: [WorkApp] = []
    private(set) var running = false
    private(set) var result: Result?
    private(set) var message: String?
    private(set) var canSave = false

    init(file: URL, development: DevelopmentModel = DevelopmentModel(),
         runningApps: @escaping @MainActor () -> [WorkApp] = WorkApp.running) {
        self.file = file
        self.development = development
        self.runningApps = runningApps
    }

    var targets: [WorkTarget] {
        apps.map(WorkTarget.app) + development.items.map(WorkTarget.development)
    }

    func refresh() async {
        guard !running else { return }
        load()
        await development.refresh()
    }

    func load() {
        apps = runningApps()
        message = nil
        do {
            presets = try JSONDecoder().decode([WorkPreset].self, from: Data(contentsOf: file))
            canSave = true
        } catch CocoaError.fileReadNoSuchFile {
            presets = []
            canSave = true
        } catch {
            presets = []
            canSave = false
            message = "プリセットを読み込めません。\(error.localizedDescription)"
        }
    }

    @discardableResult
    func save(name: String, targets: [WorkTarget]) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !targets.isEmpty, !presets.contains(where: { $0.name == name }) else {
            message = "対象を選び、未使用のプリセット名を入力してください。"
            return false
        }
        let keys = Set(targets.map(\.presetKey))
        let preset = WorkPreset(name: name, keys: keys.sorted())
        guard keys.count == targets.count, preset.selection(in: self.targets) == Set(targets.map(\.id)) else {
            message = "対象を一意に特定できません。複数起動していないか確認して、一覧を更新してください。"
            return false
        }
        return write(presets + [preset])
    }

    func delete(_ preset: WorkPreset) {
        _ = write(presets.filter { $0.id != preset.id })
    }

    private func write(_ next: [WorkPreset]) -> Bool {
        guard canSave else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            presets = next
            message = nil
            return true
        } catch {
            message = "プリセットを保存できません。\(error.localizedDescription)"
            return false
        }
    }

    /// 確認画面に表示した実行インスタンスを固定する。保存キーからの再検索はしない。
    func runConfirmed(_ plan: [WorkTarget],
                      measure: @MainActor () async -> HealthSnapshot = { await HealthSampler.measure().0 },
                      quit: @MainActor (WorkApp) -> String = WorkApp.requestQuit) async {
        guard !running, !development.isBusy, !plan.isEmpty else { return }
        running = true
        defer { running = false }
        result = nil
        let before = await measure()
        let services = plan.compactMap { if case .development(let item) = $0 { return item }; return nil }
        var messages = await development.stop(services)
        for case .app(let app) in plan {
            messages.append("\(app.name)　\(quit(app))")
        }
        // 保存ダイアログなどによっては終了要求の後も動いている。終了済みとはみなさない。
        let after = await measure()
        apps = runningApps()
        result = Result(before: before, after: after, messages: messages)
    }

    /// 保存の確認などが済んだ後、終了要求を繰り返さずに比較の右側だけを更新する。
    func remeasure(after measure: @MainActor () async -> HealthSnapshot = { await HealthSampler.measure().0 }) async {
        guard let result, !running else { return }
        running = true
        defer { running = false }
        self.result = Result(before: result.before, after: await measure(), messages: result.messages)
    }

    func dismissResult() { result = nil }
}

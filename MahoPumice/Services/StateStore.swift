import Foundation
import MahoPumiceKit
import os

/// ~/Library/Application Support/Maho Pumice/state.json に設定と記録を保存する
struct StateStore {
    private let fileURL: URL
    private let homeDirectory: String
    var workPresets: URL { fileURL.deletingLastPathComponent().appendingPathComponent("work-presets.json") }
    var diskReports: DiskReportStore { DiskReportStore(homeDirectory: homeDirectory) }
    var memoryHistory: MemoryHistoryStore { MemoryHistoryStore(homeDirectory: homeDirectory) }
    private static let logger = Logger(subsystem: HelperConstants.appBundleIdentifier, category: "store")

    init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
        let support = ProductStorage(homeDirectory: homeDirectory).support
        fileURL = support.appendingPathComponent("state.json")
    }

    /// AppModel が除外履歴や通知設定を読み込む前に実行する。
    func prepareForLaunch(defaults: UserDefaults = .standard, legacyDomain: String = "com.dtsuka.MacMainte") throws {
        try ProductStorage(homeDirectory: homeDirectory).migrateUserFiles { url in
            _ = try Self.decoder.decode(AppData.self, from: Data(contentsOf: url))
        }
        // ウインドウの位置など、macOS が保存した値は引き継がない。
        if defaults.object(forKey: "lowSpaceThresholdGB") == nil,
           let legacy = defaults.persistentDomain(forName: legacyDomain),
           let threshold = legacy["lowSpaceThresholdGB"] as? Int {
            defaults.set(threshold, forKey: "lowSpaceThresholdGB")
            if let warned = legacy["hasWarnedAboutLowSpace"] as? Bool {
                defaults.set(warned, forKey: "hasWarnedAboutLowSpace")
            }
        }
    }

    func load() -> AppData {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .initial(homeDirectory: homeDirectory)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try Self.decoder.decode(AppData.self, from: data)
        } catch {
            // 読めないファイルを初期値で上書きして記録を失わないよう、退避してから初期値で始める
            let broken = fileURL.deletingPathExtension().appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: fileURL, to: broken)
            Self.logger.error("state.json を読めなかったため \(broken.lastPathComponent, privacy: .public) に退避しました: \(error.localizedDescription, privacy: .public)")
            // 新規の環境とは区別し、補助プログラムが登録済みなら除外の管理を続けられるようにする
            var data = AppData.initial(homeDirectory: homeDirectory)
            data.privilegedFeaturesEnabled = nil
            return data
        }
    }

    func save(_ appData: AppData) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Self.encoder.encode(appData)
        try data.write(to: fileURL, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

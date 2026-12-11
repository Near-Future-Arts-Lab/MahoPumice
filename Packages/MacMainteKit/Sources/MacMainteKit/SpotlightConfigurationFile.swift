import Foundation

public enum SpotlightConfigurationError: Error, Equatable, Sendable {
    /// 設定ファイルが見えない・読めない（フルディスクアクセスがないときもこうなる）
    case configurationUnreadable
    case invalidFormat
    case verificationFailed
}

/// Spotlight の設定ファイルのうち、除外リストだけを読み書きする（補助プログラムが root で使う）
public struct SpotlightConfigurationFile: Sendable {
    public static let exclusionsKey = "Exclusions"

    public var configurationURL: URL
    /// アプリが足したパスの記録
    public var managedListURL: URL
    public var backupDirectory: URL
    public var maxBackups: Int

    public init(configurationURL: URL, managedListURL: URL, backupDirectory: URL, maxBackups: Int = 3) {
        self.configurationURL = configurationURL
        self.managedListURL = managedListURL
        self.backupDirectory = backupDirectory
        self.maxBackups = maxBackups
    }

    public func canReadConfiguration() -> Bool {
        (try? readConfiguration()) != nil
    }

    public func managedPaths() -> Set<String> {
        guard let data = try? Data(contentsOf: managedListURL),
              let paths = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(paths)
    }

    /// 除外リストのうちアプリが管理する分を desired にそろえる。変化がなければ何も書かない
    public func apply(desired: Set<String>, now: Date) throws -> SpotlightExclusionPlan {
        // ファイルが見えないまま書くと新規作成で本物を上書きしかねないので、必ず読めてから進む
        var (configuration, format) = try readConfiguration()
        let current = configuration[Self.exclusionsKey] as? [String] ?? []
        let previouslyManaged = managedPaths()
        let plan = SpotlightExclusionPlanner.plan(current: current, previouslyManaged: previouslyManaged, desired: desired)

        if plan.changed {
            try backUpConfiguration(now: now)
            configuration[Self.exclusionsKey] = plan.exclusions
            let data = try PropertyListSerialization.data(fromPropertyList: configuration, format: format, options: 0)
            try replaceConfiguration(with: data)

            let (written, _) = try readConfiguration()
            guard written[Self.exclusionsKey] as? [String] == plan.exclusions else {
                throw SpotlightConfigurationError.verificationFailed
            }
        }
        if plan.managed != previouslyManaged {
            try saveManaged(plan.managed)
        }
        return plan
    }

    private func readConfiguration() throws -> ([String: Any], PropertyListSerialization.PropertyListFormat) {
        guard let data = try? Data(contentsOf: configurationURL) else {
            throw SpotlightConfigurationError.configurationUnreadable
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let dictionary = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any] else {
            throw SpotlightConfigurationError.invalidFormat
        }
        return (dictionary, format)
    }

    /// 置き換えても元の持ち主と権限が変わらないようにする
    private func replaceConfiguration(with data: Data) throws {
        let fileManager = FileManager.default
        let original = try fileManager.attributesOfItem(atPath: configurationURL.path)
        try data.write(to: configurationURL, options: .atomic)
        var restored: [FileAttributeKey: Any] = [:]
        for key in [FileAttributeKey.posixPermissions, .ownerAccountID, .groupOwnerAccountID] {
            restored[key] = original[key]
        }
        try fileManager.setAttributes(restored, ofItemAtPath: configurationURL.path)
    }

    private func backUpConfiguration(now: Date) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let milliseconds = Int(now.timeIntervalSince1970 * 1000)
        let destination = backupDirectory.appendingPathComponent("VolumeConfiguration-\(milliseconds).plist")
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: configurationURL, to: destination)

        // ファイル名の数字は時刻なので、名前順で古いものから消す
        let backups = try fileManager.contentsOfDirectory(atPath: backupDirectory.path)
            .filter { $0.hasPrefix("VolumeConfiguration-") }
            .sorted()
        for name in backups.dropLast(maxBackups) {
            try fileManager.removeItem(at: backupDirectory.appendingPathComponent(name))
        }
    }

    private func saveManaged(_ paths: Set<String>) throws {
        try FileManager.default.createDirectory(at: managedListURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(paths.sorted())
        try data.write(to: managedListURL, options: .atomic)
    }
}

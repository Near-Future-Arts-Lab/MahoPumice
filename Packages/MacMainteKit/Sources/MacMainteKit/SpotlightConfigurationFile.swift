import Foundation

public enum SpotlightConfigurationError: Error, Equatable, Sendable {
    /// 設定ファイルが見えない・読めない（フルディスクアクセスがないときもこうなる）
    case configurationUnreadable
    case invalidFormat
    case invalidManagedList
    case recoveryConflict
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

    public func managedPaths(for userID: UInt32? = nil) throws -> Set<String> {
        let state = try readState().ownership
        guard let userID else { return state.managed }
        return state.managed.intersection(state.requests[String(userID)] ?? [])
    }

    /// この接続元の要望だけを置き換え、全利用者分をまとめて反映する。
    public func apply(
        desired: Set<String>, userID: UInt32, releasingLegacyPaths: Set<String> = [], now: Date
    ) throws -> SpotlightExclusionPlan {
        let state = try readState()
        var next = state.ownership
        let plan = next.reconcile(
            current: state.paths, userID: userID, desired: desired, releasingLegacyPaths: releasingLegacyPaths
        )
        try commit(state, paths: plan.exclusions, ownership: next, now: now)
        return plan
    }

    public func userExclusions() throws -> [String] {
        let state = try readState()
        return state.paths.filter { !state.ownership.managed.contains($0) }
    }

    /// アプリでも必要なパスは除外したまま管理を引き継ぐ。別の利用者の要望も含む。
    public func removeUserExclusions(_ paths: Set<String>, now: Date) throws -> [String] {
        let state = try readState()
        var next = state.ownership
        let targets = Set(state.paths).intersection(paths).subtracting(next.managed)
        guard !targets.isEmpty else { return [] }

        next.managed.formUnion(targets.intersection(next.requestedPaths))
        let removed = targets.subtracting(next.managed)
        try commit(state, paths: state.paths.filter { !removed.contains($0) }, ownership: next, now: now)
        return targets.sorted()
    }

    /// 利用者の除外に移したものは、アプリが管理を終了しても残す。
    public func addUserExclusions(_ paths: Set<String>, now: Date) throws -> [String] {
        let state = try readState()
        var next = state.ownership
        let added = paths.subtracting(state.paths)
        let takenOver = next.managed.intersection(paths)
        next.managed.subtract(paths)
        try commit(state, paths: state.paths + added.sorted(), ownership: next, now: now)
        return added.union(takenOver).sorted()
    }

    private struct State {
        let configuration: [String: Any]
        let format: PropertyListSerialization.PropertyListFormat
        let paths: [String]
        let ownership: SpotlightOwnership
    }

    private func readState() throws -> State {
        let (configuration, format, paths) = try readConfiguration()
        let ownership = try SpotlightLedger.load(from: managedListURL, current: paths)
        return State(configuration: configuration, format: format, paths: paths, ownership: ownership)
    }

    private func commit(_ state: State, paths: [String], ownership: SpotlightOwnership, now: Date) throws {
        let ownershipChanged = ownership != state.ownership
        if paths != state.paths {
            if ownershipChanged {
                let pending = SpotlightLedger.Pending(
                    next: ownership,
                    added: Set(paths).subtracting(state.paths),
                    removed: Set(state.paths).subtracting(paths)
                )
                try SpotlightLedger(committed: state.ownership, pending: pending).save(to: managedListURL)
            }
            var configuration = state.configuration
            configuration[Self.exclusionsKey] = paths
            try write(configuration, format: state.format, now: now)
        }
        if ownershipChanged {
            try SpotlightLedger(committed: ownership).save(to: managedListURL)
        }
    }

    /// バックアップを取ってから書き換え、書いた内容を読み直して確かめる
    private func write(_ configuration: [String: Any], format: PropertyListSerialization.PropertyListFormat, now: Date) throws {
        try backUpConfiguration(now: now)
        let data = try PropertyListSerialization.data(fromPropertyList: configuration, format: format, options: 0)
        try replaceConfiguration(with: data)

        let (_, _, written) = try readConfiguration()
        guard written == configuration[Self.exclusionsKey] as? [String] else {
            throw SpotlightConfigurationError.verificationFailed
        }
    }

    private func readConfiguration() throws -> ([String: Any], PropertyListSerialization.PropertyListFormat, [String]) {
        guard let data = try? Data(contentsOf: configurationURL) else {
            throw SpotlightConfigurationError.configurationUnreadable
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let dictionary = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any] else {
            throw SpotlightConfigurationError.invalidFormat
        }
        guard let value = dictionary[Self.exclusionsKey] else { return (dictionary, format, []) }
        guard let paths = value as? [String] else { throw SpotlightConfigurationError.invalidFormat }
        return (dictionary, format, paths)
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
}

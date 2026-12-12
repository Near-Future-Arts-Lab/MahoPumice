import Foundation

public enum HelperConstants {
    public static let machServiceName = "com.dtsuka.MacMainte.Helper"
    public static let launchDaemonPlistName = "com.dtsuka.MacMainte.Helper.plist"
    public static let appBundleIdentifier = "com.dtsuka.MacMainte"
}

/// アプリと root の補助プログラムの間のやりとり。結果は JSON で返す
@objc public protocol SpotlightHelperProtocol {
    /// アプリが管理する Spotlight 除外を paths にそろえる。成功時は SpotlightApplyResult の JSON
    func applySpotlightExclusions(_ paths: [String], releasingLegacyPaths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// 設定ファイルを読めるか（フルディスクアクセスがあるか）など。成功時は SpotlightHelperStatus の JSON
    func fetchStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// システム設定などで入れた Spotlight と Time Machine の除外。成功時は SystemExclusions の JSON
    func fetchSystemExclusions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// システム設定などで入れた Spotlight の除外を外す。成功時は ExclusionUpdateResult の JSON
    func removeSpotlightUserExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Time Machine のパスで指定した除外（システム設定の「バックアップから除外する項目」）を外す。成功時は ExclusionUpdateResult の JSON
    func removeTimeMachinePathExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// システム設定から入れたのと同じ、利用者の Spotlight 除外として入れる。成功時は ExclusionUpdateResult の JSON
    func addSpotlightUserExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Time Machine のパスで指定した除外として入れる。成功時は ExclusionUpdateResult の JSON
    func addTimeMachinePathExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

public struct SystemExclusions: Codable, Equatable, Sendable {
    /// Spotlight の除外リストのうち、アプリが足したもの以外
    public var spotlight: [String]
    /// Time Machine のパスで指定した除外（SkipPaths）
    public var timeMachine: [String]

    public init(spotlight: [String], timeMachine: [String]) {
        self.spotlight = spotlight
        self.timeMachine = timeMachine
    }
}

/// 除外の追加や削除の結果
public struct ExclusionUpdateResult: Codable, Equatable, Sendable {
    /// 追加できた、または外せたパス
    public var updated: [String]
    /// できなかったものと、その理由
    public var failures: [String]

    public init(updated: [String], failures: [String]) {
        self.updated = updated
        self.failures = failures
    }
}

public struct SpotlightApplyResult: Codable, Equatable, Sendable {
    public var added: Int
    public var removed: Int
    public var managedCount: Int
    public var restartedSpotlight: Bool
    public var canUnregisterHelper: Bool

    public init(added: Int, removed: Int, managedCount: Int, restartedSpotlight: Bool, canUnregisterHelper: Bool) {
        self.added = added
        self.removed = removed
        self.managedCount = managedCount
        self.restartedSpotlight = restartedSpotlight
        self.canUnregisterHelper = canUnregisterHelper
    }
}

public struct SpotlightHelperStatus: Codable, Equatable, Sendable {
    public var canReadConfiguration: Bool
    public var managedCount: Int

    public init(canReadConfiguration: Bool, managedCount: Int) {
        self.canReadConfiguration = canReadConfiguration
        self.managedCount = managedCount
    }
}

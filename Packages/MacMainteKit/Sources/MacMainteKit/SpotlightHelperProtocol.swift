import Foundation

public enum HelperConstants {
    public static let machServiceName = "com.dtsuka.MacMainte.Helper"
    public static let launchDaemonPlistName = "com.dtsuka.MacMainte.Helper.plist"
    public static let appBundleIdentifier = "com.dtsuka.MacMainte"
}

/// アプリと root の補助プログラムの間のやりとり。結果は JSON で返す
@objc public protocol SpotlightHelperProtocol {
    /// アプリが管理する Spotlight 除外を paths にそろえる。成功時は SpotlightApplyResult の JSON
    func applySpotlightExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// 設定ファイルを読めるか（フルディスクアクセスがあるか）など。成功時は SpotlightHelperStatus の JSON
    func fetchStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

public struct SpotlightApplyResult: Codable, Equatable, Sendable {
    public var added: Int
    public var removed: Int
    public var managedCount: Int
    public var restartedSpotlight: Bool

    public init(added: Int, removed: Int, managedCount: Int, restartedSpotlight: Bool) {
        self.added = added
        self.removed = removed
        self.managedCount = managedCount
        self.restartedSpotlight = restartedSpotlight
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

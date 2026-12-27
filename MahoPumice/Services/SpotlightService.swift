import Foundation
import MahoPumiceKit
import ServiceManagement
import Synchronization

enum HelperClientError: LocalizedError {
    case unavailable
    case helperFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "補助プログラムに接続できませんでした"
        case .helperFailed(let message): message
        }
    }
}

/// continuation を一度だけ再開するための入れ物（XPC は返事とエラーの両方が来ることがある）
private final class ResumeOnce<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, Error>?>

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = Mutex(continuation)
    }

    func resume(with result: Result<Value, Error>) {
        let pending = continuation.withLock { current -> CheckedContinuation<Value, Error>? in
            defer { current = nil }
            return current
        }
        pending?.resume(with: result)
    }
}

@MainActor
protocol SpotlightServicing {
    /// 許可待ちも含め、補助プログラムが登録されているか（補助プログラムは呼ばない）
    var isRegistered: Bool { get }
    func register() throws
    func unregister() async throws
    func currentState() async -> SpotlightState
    func sync(paths: [String], releasingLegacyPaths: [String]) async -> (state: SpotlightState, canUnregisterHelper: Bool)
    func fetchSystemExclusions() async throws -> SystemExclusions
    func removeSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult
    func removeTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult
    func addSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult
    func addTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult
}

/// root の補助プログラムとのやりとりと、その登録状態の管理
struct SpotlightService: SpotlightServicing {
    private var daemon: SMAppService { SMAppService.daemon(plistName: HelperConstants.launchDaemonPlistName) }

    var isRegistered: Bool {
        switch daemon.status {
        case .enabled, .requiresApproval: true
        default: false
        }
    }

    func register() throws {
        try daemon.register()
    }

    func unregister() async throws {
        try await daemon.unregister()
    }

    /// 登録状態と、補助プログラムが設定ファイルを読めるかを調べる
    func currentState() async -> SpotlightState {
        switch daemon.status {
        case .notRegistered, .notFound:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .enabled:
            do {
                let status: SpotlightHelperStatus = try await call { proxy, reply in proxy.fetchStatus(withReply: reply) }
                return status.canReadConfiguration ? .active(managedCount: status.managedCount) : .needsFullDiskAccess
            } catch {
                return .failed(error.localizedDescription)
            }
        @unknown default:
            return .failed("補助プログラムの状態を判別できません")
        }
    }

    /// ほかのユーザーの管理対象があるときは、共有の補助プログラムを残す。
    func sync(paths: [String], releasingLegacyPaths: [String]) async -> (state: SpotlightState, canUnregisterHelper: Bool) {
        let state = await currentState()
        guard case .active = state else { return (state, false) }
        do {
            let result: SpotlightApplyResult = try await call { proxy, reply in
                proxy.applySpotlightExclusions(paths, releasingLegacyPaths: releasingLegacyPaths, withReply: reply)
            }
            return (.active(managedCount: result.managedCount), result.canUnregisterHelper)
        } catch {
            return (.failed(error.localizedDescription), false)
        }
    }

    /// システム設定などで入れた除外。補助プログラムが使える状態のときだけ呼ぶ
    func fetchSystemExclusions() async throws -> SystemExclusions {
        try await call { proxy, reply in proxy.fetchSystemExclusions(withReply: reply) }
    }

    func removeSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult {
        try await call { proxy, reply in proxy.removeSpotlightUserExclusions(paths, withReply: reply) }
    }

    func removeTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult {
        try await call { proxy, reply in proxy.removeTimeMachinePathExclusions(paths, withReply: reply) }
    }

    func addSpotlightUserExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult {
        try await call { proxy, reply in proxy.addSpotlightUserExclusions(paths, withReply: reply) }
    }

    func addTimeMachinePathExclusions(_ paths: [String]) async throws -> ExclusionUpdateResult {
        try await call { proxy, reply in proxy.addTimeMachinePathExclusions(paths, withReply: reply) }
    }

    private func call<Value: Decodable & Sendable>(
        _ body: @escaping (SpotlightHelperProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> Value {
        let connection = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: SpotlightHelperProtocol.self)
        connection.resume()
        defer { connection.invalidate() }

        return try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.resume(with: .failure(error))
            }
            guard let helper = proxy as? SpotlightHelperProtocol else {
                once.resume(with: .failure(HelperClientError.unavailable))
                return
            }
            body(helper) { data, message in
                if let data, let value = try? JSONDecoder().decode(Value.self, from: data) {
                    once.resume(with: .success(value))
                } else {
                    once.resume(with: .failure(HelperClientError.helperFailed(message ?? "補助プログラムから結果が返りませんでした")))
                }
            }
        }
    }
}

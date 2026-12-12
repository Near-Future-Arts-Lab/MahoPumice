import Foundation
import MahoPumiceKit
import os
import Security
import Synchronization

// root で動き、Spotlight と Time Machine の除外リストの書き換えと Spotlight の再起動だけを受け持つ

enum HelperEnvironment {
    static let logger = Logger(subsystem: HelperConstants.machServiceName, category: "helper")

    /// 移行できない場合は、空の台帳として扱わず Spotlight の読み書きを中断する。
    static var configurationFile: SpotlightConfigurationFile {
        get throws {
            let storage = ProductStorage(homeDirectory: "/")
            try storage.prepareHelperStorage()
            return SpotlightConfigurationFile(
                configurationURL: URL(fileURLWithPath: "/System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist"),
                managedListURL: storage.support.appendingPathComponent("spotlight-managed.json"),
                backupDirectory: storage.support.appendingPathComponent("backups")
            )
        }
    }

    /// 自分の署名のチームID。アプリが同じチームで署名されているかの確認に使う
    static func teamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any]
        else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// システム設定の「バックアップから除外する項目」は /Library/Preferences/com.apple.TimeMachine.plist の SkipPaths にある
enum TimeMachinePreferences {
    // CFString は Sendable ではないので、static には String で持ち、使うときに変換する
    private static var domain: CFString { "com.apple.TimeMachine" as CFString }
    private static var skipPathsKey: CFString { "SkipPaths" as CFString }

    static func skipPaths() -> [String] {
        // tmutil など別のプロセスが書き換えたあとでも、最新の値を読む
        CFPreferencesSynchronize(domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(skipPathsKey, domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost) as? [String] ?? []
    }

    /// tmutil はその場所に何もないと除外を外せないので、そういうものは一覧から直接消す
    static func removeFromSkipPaths(_ paths: Set<String>) -> Bool {
        let remaining = skipPaths().filter { !paths.contains($0) }
        CFPreferencesSetValue(skipPathsKey, remaining as CFArray, domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)
    }

    /// パスで指定した除外を入れる（addexclusion）か外す（removeexclusion）。失敗したときは理由を返す
    static func changeExclusionWithTmutil(_ verb: String, _ path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = [verb, "-p", path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? "tmutil が終了コード \(process.terminationStatus) で失敗しました" : message
        } catch {
            return error.localizedDescription
        }
    }
}

/// 依頼が途切れたら終了する。次の依頼で launchd が起動し直すので、そのときフルディスクアクセスの変更や
/// アプリの更新で入れ替わった補助プログラムが使われる（動き続けると、最初の拒否の判定が覚えられたままになる）
enum IdleExit {
    // launchd は10秒より短い間隔では起動し直さないので、それより長く待つ
    private static let delay: DispatchTimeInterval = .seconds(10)
    private static let latestTicket = Mutex(0)

    /// 依頼を受けたときと、処理し終えたときに呼ぶ。最後に呼ばれてから delay の間、何もなければ終了する
    static func schedule(on queue: DispatchQueue) {
        let ticket = latestTicket.withLock { value in
            value += 1
            return value
        }
        queue.asyncAfter(deadline: .now() + delay) {
            if latestTicket.withLock({ $0 == ticket }) {
                HelperEnvironment.logger.info("依頼がないので終了します")
                exit(0)
            }
        }
    }
}

final class SpotlightHelper: NSObject, SpotlightHelperProtocol {
    // 書き換えが重ならないよう1本の列で処理する
    static let queue = DispatchQueue(label: HelperConstants.machServiceName + ".spotlight")

    private let userID: uid_t

    init(userID: uid_t) {
        self.userID = userID
    }

    func applySpotlightExclusions(_ paths: [String], releasingLegacyPaths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async { [userID] in
            defer { IdleExit.schedule(on: Self.queue) }
            if let message = Self.invalidPathsMessage(paths + releasingLegacyPaths) {
                reply(nil, message)
                return
            }
            do {
                let desired = Set(paths)
                let plan = try HelperEnvironment.configurationFile.apply(
                    desired: desired, userID: userID, releasingLegacyPaths: Set(releasingLegacyPaths), now: Date()
                )
                let restarted = plan.changed ? Self.restartSpotlight() : false
                HelperEnvironment.logger.info("Spotlight 除外: 追加 \(plan.added.count) 件、削除 \(plan.removed.count) 件")
                let result = SpotlightApplyResult(
                    added: plan.added.count,
                    removed: plan.removed.count,
                    managedCount: plan.managed.intersection(desired).count,
                    restartedSpotlight: restarted,
                    canUnregisterHelper: plan.canUnregisterHelper
                )
                reply(try JSONEncoder().encode(result), nil)
            } catch {
                HelperEnvironment.logger.error("Spotlight 除外の書き換えに失敗: \(String(describing: error), privacy: .public)")
                reply(nil, Self.message(for: error))
            }
        }
    }

    func fetchStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async { [userID] in
            defer { IdleExit.schedule(on: Self.queue) }
            do {
                let file = try HelperEnvironment.configurationFile
                let status: SpotlightHelperStatus
                do {
                    status = SpotlightHelperStatus(canReadConfiguration: true, managedCount: try file.managedPaths(for: userID).count)
                } catch SpotlightConfigurationError.configurationUnreadable {
                    status = SpotlightHelperStatus(canReadConfiguration: false, managedCount: 0)
                }
                reply(try JSONEncoder().encode(status), nil)
            } catch {
                reply(nil, Self.message(for: error))
            }
        }
    }

    func fetchSystemExclusions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            do {
                let exclusions = SystemExclusions(
                    spotlight: try HelperEnvironment.configurationFile.userExclusions(),
                    timeMachine: TimeMachinePreferences.skipPaths()
                )
                reply(try JSONEncoder().encode(exclusions), nil)
            } catch {
                reply(nil, Self.message(for: error))
            }
        }
    }

    func removeSpotlightUserExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            // 除外リストにあるものと一致したものしか消さないので、パスの形は確かめなくてよい
            do {
                let removed = try HelperEnvironment.configurationFile.removeUserExclusions(Set(paths), now: Date())
                if !removed.isEmpty {
                    _ = Self.restartSpotlight()
                }
                HelperEnvironment.logger.info("システム設定の Spotlight 除外を \(removed.count) 件外しました")
                let missed = Set(paths).subtracting(removed).sorted()
                let result = ExclusionUpdateResult(
                    updated: removed,
                    failures: missed.map { "\($0): Spotlight の除外リストにないか、このアプリが管理しています" }
                )
                reply(try JSONEncoder().encode(result), nil)
            } catch {
                HelperEnvironment.logger.error("Spotlight 除外を外せませんでした: \(String(describing: error), privacy: .public)")
                reply(nil, Self.message(for: error))
            }
        }
    }

    func removeTimeMachinePathExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            // root で tmutil に渡すので、いま一覧にあるものだけを受け付ける
            let listed = Set(TimeMachinePreferences.skipPaths())
            var failures: [String] = []
            var attempted: [String] = []
            var missingPaths: Set<String> = []
            for path in Set(paths).sorted() {
                guard listed.contains(path) else {
                    failures.append("\(path): Time Machine の除外リストにありません")
                    continue
                }
                if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
                    if let message = TimeMachinePreferences.changeExclusionWithTmutil("removeexclusion", path) {
                        failures.append("\(path): \(message)")
                        continue
                    }
                } else {
                    missingPaths.insert(path)
                }
                attempted.append(path)
            }
            if !missingPaths.isEmpty, !TimeMachinePreferences.removeFromSkipPaths(missingPaths) {
                HelperEnvironment.logger.error("Time Machine の設定に書き込めませんでした")
            }

            // 外せたかどうかは、一覧を読み直して確かめる
            let remaining = Set(TimeMachinePreferences.skipPaths())
            let removed = attempted.filter { !remaining.contains($0) }
            failures += attempted.filter { remaining.contains($0) }.map { "\($0): 外したはずですが、Time Machine の除外リストに残っています" }
            HelperEnvironment.logger.info("Time Machine のパス除外を \(removed.count) 件外しました")
            do {
                reply(try JSONEncoder().encode(ExclusionUpdateResult(updated: removed, failures: failures)), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    func addSpotlightUserExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            if let message = Self.invalidPathsMessage(paths) {
                reply(nil, message)
                return
            }
            do {
                let added = try HelperEnvironment.configurationFile.addUserExclusions(Set(paths), now: Date())
                if !added.isEmpty {
                    _ = Self.restartSpotlight()
                }
                HelperEnvironment.logger.info("Spotlight 除外を利用者の除外として \(added.count) 件入れました")
                reply(try JSONEncoder().encode(ExclusionUpdateResult(updated: added, failures: [])), nil)
            } catch {
                HelperEnvironment.logger.error("Spotlight 除外を入れられませんでした: \(String(describing: error), privacy: .public)")
                reply(nil, Self.message(for: error))
            }
        }
    }

    func addTimeMachinePathExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            if let message = Self.invalidPathsMessage(paths) {
                reply(nil, message)
                return
            }
            // すでに一覧にあるものは何もしない
            let listed = Set(TimeMachinePreferences.skipPaths())
            var failures: [String] = []
            var attempted: [String] = []
            for path in Set(paths).subtracting(listed).sorted() {
                if let message = TimeMachinePreferences.changeExclusionWithTmutil("addexclusion", path) {
                    failures.append("\(path): \(message)")
                } else {
                    attempted.append(path)
                }
            }

            // 入ったかどうかは、一覧を読み直して確かめる
            let current = Set(TimeMachinePreferences.skipPaths())
            let added = attempted.filter { current.contains($0) }
            failures += attempted.filter { !current.contains($0) }.map { "\($0): 追加したはずですが、Time Machine の除外リストにありません" }
            HelperEnvironment.logger.info("Time Machine のパス除外を \(added.count) 件入れました")
            do {
                reply(try JSONEncoder().encode(ExclusionUpdateResult(updated: added, failures: failures)), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }

    /// 外から来る値なので、絶対パスで . や .. を含まないものだけを受け付ける。不正なものがあれば理由を返す
    private static func invalidPathsMessage(_ paths: [String]) -> String? {
        let invalid = paths.filter { !$0.hasPrefix("/") || ($0 as NSString).standardizingPath != $0 || $0.contains("\n") }
        return invalid.isEmpty ? nil : "不正なパスが含まれています: \(invalid.prefix(3).joined(separator: ", "))"
    }

    /// launchctl kickstart は SIP で拒否されるので、mds を止めて launchd に起動し直させる
    private static func restartSpotlight() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["mds"]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            HelperEnvironment.logger.error("mds の再起動に失敗: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func message(for error: Error) -> String {
        switch error as? SpotlightConfigurationError {
        case .configurationUnreadable:
            return "Spotlight の設定ファイルを読めません。Maho Pumice にフルディスクアクセスを許可してください"
        case .invalidFormat:
            return "Spotlight の設定ファイルの形式を読み取れませんでした"
        case .invalidManagedList:
            return "Spotlight の管理記録の形式を読み取れないため、設定を変更しませんでした"
        case .recoveryConflict:
            return "中断した更新の前後どちらとも Spotlight の除外が一致しないため、設定と管理記録をそのまま残しました"
        case .verificationFailed:
            return "Spotlight の設定ファイルを書き換えましたが、確認で内容が一致しませんでした"
        case nil:
            return error.localizedDescription
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: SpotlightHelperProtocol.self)
        newConnection.exportedObject = SpotlightHelper(userID: newConnection.effectiveUserIdentifier)
        newConnection.resume()
        return true
    }
}

guard let teamIdentifier = HelperEnvironment.teamIdentifier() else {
    // 署名のチームが確かめられないと、誰からの依頼でも受け付けてしまうので起動しない
    HelperEnvironment.logger.error("署名のチームIDを取得できないため終了します")
    exit(1)
}

let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
// 同じチームで署名された Maho Pumice.app からの接続だけを受け付ける
listener.setConnectionCodeSigningRequirement(
    "anchor apple generic and identifier \"\(HelperConstants.appBundleIdentifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
)
let listenerDelegate = ListenerDelegate()
listener.delegate = listenerDelegate
listener.resume()
HelperEnvironment.logger.info("補助プログラムを起動しました")
// 起動のきっかけになった接続が依頼を送らずに終わっても、残り続けないようにする
IdleExit.schedule(on: SpotlightHelper.queue)
dispatchMain()

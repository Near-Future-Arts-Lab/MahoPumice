import Foundation
import MacMainteKit
import os
import Security
import Synchronization

// root で動き、Spotlight の除外リストの書き換えと Spotlight の再起動だけを受け持つ

enum HelperEnvironment {
    static let logger = Logger(subsystem: HelperConstants.machServiceName, category: "helper")

    static let configurationFile = SpotlightConfigurationFile(
        configurationURL: URL(fileURLWithPath: "/System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist"),
        managedListURL: URL(fileURLWithPath: "/Library/Application Support/MacMainte/spotlight-managed.json"),
        backupDirectory: URL(fileURLWithPath: "/Library/Application Support/MacMainte/backups")
    )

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
    static let queue = DispatchQueue(label: "com.dtsuka.MacMainte.Helper.spotlight")

    func applySpotlightExclusions(_ paths: [String], withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.schedule(on: Self.queue)
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            // 外から来る値なので、絶対パスで . や .. を含まないものだけを受け付ける
            let invalid = paths.filter { !$0.hasPrefix("/") || ($0 as NSString).standardizingPath != $0 || $0.contains("\n") }
            guard invalid.isEmpty else {
                reply(nil, "不正なパスが含まれています: \(invalid.prefix(3).joined(separator: ", "))")
                return
            }
            do {
                let plan = try HelperEnvironment.configurationFile.apply(desired: Set(paths), now: Date())
                let restarted = plan.changed ? Self.restartSpotlight() : false
                HelperEnvironment.logger.info("Spotlight 除外: 追加 \(plan.added.count) 件、削除 \(plan.removed.count) 件")
                let result = SpotlightApplyResult(
                    added: plan.added.count,
                    removed: plan.removed.count,
                    managedCount: plan.managed.count,
                    restartedSpotlight: restarted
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
        Self.queue.async {
            defer { IdleExit.schedule(on: Self.queue) }
            let file = HelperEnvironment.configurationFile
            let status = SpotlightHelperStatus(
                canReadConfiguration: file.canReadConfiguration(),
                managedCount: file.managedPaths().count
            )
            do {
                reply(try JSONEncoder().encode(status), nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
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
            return "Spotlight の設定ファイルを読めません。MacMainte にフルディスクアクセスを許可してください"
        case .invalidFormat:
            return "Spotlight の設定ファイルの形式を読み取れませんでした"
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
        newConnection.exportedObject = SpotlightHelper()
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
// 同じチームで署名された MacMainte.app からの接続だけを受け付ける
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

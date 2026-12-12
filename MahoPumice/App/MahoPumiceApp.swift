import AppKit
import SwiftUI

enum WindowID {
    static let exclusions = "exclusion-list"
    static let disk = "disk-usage"
    static let memory = "memory"
    static let settings = "settings"
}

@main
struct MahoPumiceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: appDelegate.model)
        } label: {
            Image(systemName: "folder.badge.minus")
                .accessibilityLabel("Maho Pumice")
        }

        Window("除外管理", id: WindowID.exclusions) {
            ExclusionManagementView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 900, height: 560)

        Window("ディスク使用量", id: WindowID.disk) {
            DiskUsageView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1120, height: 700)

        Window("メモリ診断", id: WindowID.memory) {
            MemoryView(monitor: appDelegate.model.memory)
        }
        .defaultLaunchBehavior(appDelegate.verifyingMemory ? .presented : .suppressed)
        .defaultSize(width: 980, height: 680)

        Window("Maho Pumice の設定", id: WindowID.settings) {
            SettingsView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    let verifyingMemory = CommandLine.arguments.contains("--verify-memory")
    #else
    let verifyingMemory = false
    #endif
    private var migrationError: Error?
    lazy var model: AppModel = {
        if !verifyingMemory {
            let store = StateStore()
            do {
                try store.prepareForLaunch()
                return AppModel(store: store)
            } catch {
                migrationError = error
            }
        }
        // 検証時・移行失敗時は実際の設定や履歴に触れない。
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MahoPumice-\(UUID().uuidString)")
        return AppModel(store: StateStore(homeDirectory: temporary.path))
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = self.model
        if let migrationError {
            // 空の除外一覧で自動同期すると既存の管理記録が失われるおそれがある。
            let alert = NSAlert()
            alert.messageText = "旧版のデータを引き継げませんでした"
            alert.informativeText = "\(migrationError.localizedDescription)\n旧版のデータは残っています。保存先の状態を確認してから、Maho Pumice を開き直してください。"
            alert.runModal()
            NSApp.terminate(nil)
        } else if verifyingMemory {
            model.memory.start()
        } else {
            model.start()
        }
    }
}

extension String {
    /// ホームを ~ で表した表示用のパス
    var abbreviatedPath: String { (self as NSString).abbreviatingWithTildeInPath }
}

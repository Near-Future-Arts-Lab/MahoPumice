import AppKit
import SwiftUI

enum WindowID {
    static let exclusions = "exclusion-list"
    static let disk = "disk-usage"
    static let diagnostics = "diagnostics"
    static let development = "development"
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
                .accessibilityLabel("MahoPumice")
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

        Window("総合診断", id: WindowID.diagnostics) {
            DiagnosticsView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(appDelegate.verifyingDiagnostics ? .presented : .suppressed)
        .defaultSize(width: 1040, height: 680)

        Window("開発環境", id: WindowID.development) {
            DevelopmentView(model: appDelegate.model.session.development)
                .frame(minWidth: 730, minHeight: 520)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 820, height: 600)

        Window("メモリ診断", id: WindowID.memory) {
            MemoryView(monitor: appDelegate.model.memory)
        }
        .defaultLaunchBehavior(appDelegate.verifyingMemory ? .presented : .suppressed)
        .defaultSize(width: 980, height: 680)

        Window("MahoPumice の設定", id: WindowID.settings) {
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
    let verifyingDiagnostics = CommandLine.arguments.contains("--verify-diagnostics")
    #else
    let verifyingMemory = false
    let verifyingDiagnostics = false
    #endif
    private var migrationError: Error?
    lazy var model: AppModel = {
        if !verifyingMemory && !verifyingDiagnostics {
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
            alert.informativeText = "\(migrationError.localizedDescription)\n旧版のデータは残っています。保存先の状態を確認してから、MahoPumice を開き直してください。"
            alert.runModal()
            NSApp.terminate(nil)
        } else if verifyingDiagnostics {
            Task { await model.health.refresh() }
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

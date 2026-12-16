import AppKit
import SwiftUI

enum WindowID { static let main = "main" }

@main
struct MahoPumiceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: appDelegate.model)
                .environment(appDelegate.navigation)
        } label: {
            Image(systemName: "folder.badge.minus")
                .accessibilityLabel("MahoPumice")
        }

        Window("MahoPumice", id: WindowID.main) {
            MainWindow(model: appDelegate.model)
                .environment(appDelegate.navigation)
        }
        .defaultLaunchBehavior(appDelegate.verifyingDiagnostics || appDelegate.verifyingMemory ? .presented : .suppressed)
        .defaultSize(width: 1120, height: 720)
        .commands {
            NavigationCommands(model: appDelegate.model, navigation: appDelegate.navigation)
            CommandGroup(replacing: .appTermination) {
                Button("ウインドウを閉じる") { appDelegate.closeAllWindows() }
                    .keyboardShortcut("q")
            }
        }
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
    lazy var navigation = AppNavigation(page: verifyingMemory ? .memory : .overview)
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
        startTrackingWindows()
        let model = self.model
        if let migrationError {
            // 空の除外一覧で自動同期すると既存の管理記録が失われるおそれがある。
            let alert = NSAlert()
            alert.messageText = "旧版のデータを引き継げませんでした"
            alert.informativeText = "\(migrationError.localizedDescription)\n旧版のデータは残っています。保存先の状態を確認してから、MahoPumice を開き直してください。"
            alert.runModal()
            NSApp.terminate(nil)
        } else if verifyingDiagnostics || verifyingMemory {
            Task { await model.health.refresh() }
            model.memory.start()
        } else {
            model.start()
        }
    }

    // LSUIElement のアプリは ⌘+Tab に出ないため、ウインドウを開いている間だけ通常アプリとして振る舞う。
    private func startTrackingWindows() {
        let center = NotificationCenter.default
        // 前面に来ずに表示されるウインドウもあるため、key になったときだけでなく見え方の変化でも判定する
        center.addObserver(self, selector: #selector(windowDidChange(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowDidChange(_:)),
                           name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose(_:)),
                           name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func windowDidChange(_ notification: Notification) {
        updateActivationPolicy(closingWindow: nil)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        // 閉じる通知の時点ではまだ表示中なので、閉じかけのウインドウを除いて数える
        updateActivationPolicy(closingWindow: notification.object as? NSWindow)
    }

    func closeAllWindows() {
        appWindows().forEach { $0.close() }
    }

    /// メニューバーの項目やポップアップはタイトルバーを持たないので、通常のウインドウだけを返す
    private func appWindows() -> [NSWindow] {
        NSApp.windows.filter { window in
            window.styleMask.contains(.titled) && (window.isVisible || window.isMiniaturized)
        }
    }

    private func updateActivationPolicy(closingWindow: NSWindow?) {
        let hasAppWindow = appWindows().contains { $0 !== closingWindow }
        let policy: NSApplication.ActivationPolicy = hasAppWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular {
            // 切り替え直後は前面に来ないことがあるため、開いたウインドウを改めて前に出す
            NSApp.activate()
        }
    }
}

extension String {
    /// ホームを ~ で表した表示用のパス
    var abbreviatedPath: String { (self as NSString).abbreviatingWithTildeInPath }
}

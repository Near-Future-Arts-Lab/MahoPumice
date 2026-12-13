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
        .commands {
            // ウインドウ表示中はメインメニューが出るため、⌘Q で常駐ごと終了しないようにする。
            // 完全な終了はメニューバーのメニューから行う。
            CommandGroup(replacing: .appTermination) {
                Button("ウインドウをすべて閉じる") { appDelegate.closeAllWindows() }
                    .keyboardShortcut("q")
            }
        }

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
        startTrackingWindows()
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

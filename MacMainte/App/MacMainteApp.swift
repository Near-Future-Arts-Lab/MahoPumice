import AppKit
import SwiftUI

enum WindowID {
    static let exclusions = "exclusion-list"
    static let disk = "disk-usage"
    static let settings = "settings"
}

@main
struct MacMainteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: appDelegate.model)
        } label: {
            Image(systemName: "folder.badge.minus")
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

        Window("MacMainte の設定", id: WindowID.settings) {
            SettingsView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }
}

extension String {
    /// ホームを ~ で表した表示用のパス
    var abbreviatedPath: String { (self as NSString).abbreviatingWithTildeInPath }
}

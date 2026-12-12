import AppKit
import SwiftUI

enum WindowID {
    static let list = "exclusion-list"
    static let systemExclusions = "system-exclusions"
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

        Window("除外一覧", id: WindowID.list) {
            ExclusionListView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 900, height: 560)

        Window("システム設定の除外", id: WindowID.systemExclusions) {
            SystemExclusionListView(model: appDelegate.model)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 860, height: 560)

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

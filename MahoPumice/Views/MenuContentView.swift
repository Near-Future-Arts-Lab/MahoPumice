import AppKit
import SwiftUI

struct MenuContentView: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        if let health = model.health.latest {
            Text("CPU \(health.cpuText)　メモリ圧迫 \(model.memory.latest?.pressure.label ?? health.pressure.label)")
            let used = model.memory.latest?.used ?? health.usedMemory
            Text("使用メモリ（概算） \(used?.memorySize ?? "不明")")
            if let space = health.space {
                Text("ディスクの空き \(space.free.diskSize)")
            }
            if HealthIssue.thermal.detected(in: health) {
                Text("⚠ 熱状態　\(health.thermalText)")
            }
        }
        if case .measured(_, let sustained) = model.processLoad, !sustained.isEmpty {
            Text("⚠ 常駐アプリの高負荷が継続中（\(sustained.count) 件）")
        }
        if model.memory.error != nil { Text("⚠ メモリの計測エラー") }
        Divider()
        PageLinks(model: model, navigation: navigation, inMenuBar: true)
        Divider()
        UpdateExclusionsButton(model: model)
            .labelStyle(.titleOnly)
            .keyboardShortcut("r")
        if model.data.isPaused {
            Button("自動除外を再開") { Task { await model.resume() } }
                .disabled(model.isCleaningUp || model.isScanning)
        }
        if !model.errors.isEmpty { Text("⚠ バックアップと検索でエラーを確認してください") }
        if !model.unreadableRoots.isEmpty { Text("⚠ 読めないフォルダがあります（設定の「権限」）") }
        if model.spotlightNeedsAttention { Text("⚠ " + model.spotlightState.summary) }
        if model.loginItemError != nil { Text("⚠ 設定の「一般」でログイン時の起動を確認してください") }
        Divider()
        PageButton(page: .settings, navigation: navigation, model: model)
            .keyboardShortcut(",")
        Button("MahoPumice を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct NavigationCommands: Commands {
    let model: AppModel
    let navigation: AppNavigation

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            PageButton(page: .settings, navigation: navigation, model: model)
                .keyboardShortcut(",")
        }
        CommandMenu("移動") {
            PageLinks(model: model, navigation: navigation, inMenuBar: false)
        }
    }
}

private struct PageLinks: View {
    let model: AppModel
    let navigation: AppNavigation
    let inMenuBar: Bool

    var body: some View {
        PageButton(page: .overview, navigation: navigation, model: model,
                   title: inMenuBar ? "MahoPumice を開く" : "概要")
            .keyboardShortcut("g", modifiers: [.command, .shift])
        PageButton(page: .memory, navigation: navigation, model: model)
            .keyboardShortcut("m", modifiers: [.command, .shift])
        PageButton(page: .disk, navigation: navigation, model: model,
                   title: model.disk.scanningRoot == nil ? nil : "ディスク（スキャン中）")
            .keyboardShortcut("d")
        if !inMenuBar {
            PageButton(page: .residents, navigation: navigation, model: model)
            PageButton(page: .logs, navigation: navigation, model: model)
        }
        PageButton(page: .development, navigation: navigation, model: model)
        if !inMenuBar {
            PageButton(page: .finish, navigation: navigation, model: model)
        }
        Divider()
        PageButton(page: .exclusions, navigation: navigation, model: model)
            .keyboardShortcut("l")
    }
}

private struct PageButton: View {
    let page: AppPage
    let navigation: AppNavigation
    let model: AppModel
    var title: String?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title ?? page.rawValue) {
            // 一括終了の進行中や確認シートの表示中は、その画面を前面に戻す。
            if !model.session.running && !NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                navigation.show(page)
            }
            openWindow(id: WindowID.main)
            NSApp.activate()
        }
    }
}

import AppKit
import SwiftUI

struct MenuContentView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(lastScanText)
        Text(model.spotlightState.summary)
        if model.data.isPaused {
            Text("自動実行は停止中")
        }
        if !model.errors.isEmpty || !model.unreadableRoots.isEmpty {
            Text("⚠️ 確認が必要な項目があります（設定を開いてください）")
        }

        Divider()

        Button(model.isScanning ? "探しています…" : "今すぐ探す") {
            Task { await model.scanNow() }
        }
        .disabled(model.isScanning)
        .keyboardShortcut("r")

        Button("除外一覧…") { open(WindowID.list) }
            .keyboardShortcut("l")
        Button("設定…") { open(WindowID.settings) }
            .keyboardShortcut(",")

        if model.data.isPaused {
            Button("自動実行を再開") {
                Task { await model.resume() }
            }
        }

        Divider()

        Button("MacMainte を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var lastScanText: String {
        guard let last = model.data.lastScanAt else { return "まだ探していません" }
        let time = last.formatted(date: .abbreviated, time: .shortened)
        return "最終実行: \(time)（新規 \(model.data.lastScanNewCount) 件）"
    }

    private func open(_ id: String) {
        openWindow(id: id)
        // メニューバーだけのアプリなので、開いたウインドウを前に出す
        NSApp.activate()
    }
}

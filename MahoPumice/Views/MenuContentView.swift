import AppKit
import SwiftUI

struct MenuContentView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(lastScanText)
        Text(model.spotlightState.summary)
        if let space = model.disk.homeSpace {
            Text("ホームの空き容量　\(space.free.diskSize) / \(space.total.diskSize)")
        }
        if let snapshot = model.memory.latest {
            Text("メモリ圧迫　\(snapshot.pressure.label)　スワップ \(snapshot.swap?.memorySize ?? "不明")")
        }
        if model.memory.error != nil {
            Text("メモリ診断でエラーが発生しました")
        }
        ForEach(loadLines, id: \.self) { line in
            Text(line)
        }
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
        .disabled(model.isScanning || model.isCleaningUp)
        .keyboardShortcut("r")

        Button("除外管理…") { open(WindowID.exclusions) }
            .keyboardShortcut("l")
        Button("メモリ診断…") { open(WindowID.memory) }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        Button(model.disk.scanningRoot == nil ? "ディスク使用量…" : "ディスク使用量（スキャン中）…") { open(WindowID.disk) }
            .keyboardShortcut("d")
        Button("設定…") { open(WindowID.settings) }
            .keyboardShortcut(",")

        if model.data.isPaused {
            Button("自動実行を再開") {
                Task { await model.resume() }
            }
            .disabled(model.isCleaningUp)
        }

        Divider()

        Button("Maho Pumice を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var lastScanText: String {
        guard let last = model.data.lastScanAt else { return "まだ探していません" }
        let time = last.formatted(date: .numeric, time: .shortened)
        return "最終実行: \(time)（新規 \(model.data.lastScanNewCount) 件）"
    }

    private var loadLines: [String] {
        switch model.processLoad {
        case .measuring:
            return ["常駐プロセスの負荷: 測定中（起動から5分後に表示）"]
        case .failed(let message):
            return ["常駐プロセスの負荷: 測れませんでした（\(message)）"]
        case .measured(let latest, let sustained):
            guard sustained.isEmpty else {
                return sustained.prefix(3).map { load in
                    "⚠️ \(load.name) が \(percentText(load.cpuPercent)) 前後で \(durationText(load.duration))続いています"
                }
            }
            let period = "直近\(durationText(latest.duration))"
            // 1% 未満はほぼ動いていないので、名前を出さない
            guard let top = latest.loads.first, top.cpuPercent >= 1 else {
                return ["常駐プロセスの負荷（\(period)）: ほぼなし"]
            }
            return ["常駐プロセスの負荷（\(period)）: 最大 \(top.name) \(percentText(top.cpuPercent))"]
        }
    }

    private func percentText(_ percent: Double) -> String {
        "\(Int(percent.rounded()))%"
    }

    private func durationText(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes)分" : "\(minutes / 60)時間\(minutes % 60)分"
    }

    private func open(_ id: String) {
        openWindow(id: id)
        // メニューバーだけのアプリなので、開いたウインドウを前に出す
        NSApp.activate()
    }
}

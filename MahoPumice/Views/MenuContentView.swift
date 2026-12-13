import AppKit
import SwiftUI

struct MenuContentView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("Mac の状態") {
            systemStatus
            Button("総合診断…") { open(WindowID.diagnostics) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("開発環境…") { open(WindowID.development) }
            Button("メモリ診断…") { open(WindowID.memory) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button(model.disk.scanningRoot == nil ? "ディスク使用量…" : "ディスク使用量（スキャン中）…") { open(WindowID.disk) }
                .keyboardShortcut("d")
        }

        Section("Time Machine・Spotlight の除外") {
            exclusionStatus
            UpdateExclusionsButton(model: model)
                .keyboardShortcut("r")
            Button("除外管理…") { open(WindowID.exclusions) }
                .keyboardShortcut("l")
            if model.data.isPaused {
                Button("自動除外を再開") {
                    Task { await model.resume() }
                }
                .disabled(model.isCleaningUp)
            }
        }

        Divider()

        if !model.errors.isEmpty {
            Text("⚠️ 設定の「一般」でエラーを確認してください")
        }
        Button("設定…") { open(WindowID.settings) }
            .keyboardShortcut(",")
        Button("MahoPumice を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private var systemStatus: some View {
        if let space = model.disk.homeSpace {
            Text("ホームの空き容量　\(space.free.diskSize) / \(space.total.diskSize)")
        }
        if let health = model.health.latest {
            Text("CPU \(health.cpuText)　熱状態 \(health.thermalText)")
        }
        if let snapshot = model.memory.latest {
            Text("使用中のメモリ　\(snapshot.used?.memorySize ?? "不明") / \(snapshot.total.memorySize)")
            Text("メモリ圧迫　\(snapshot.pressure.label)　スワップ \(snapshot.swap?.memorySize ?? "不明")")
        }
        if model.memory.error != nil {
            Text("メモリ診断でエラーが発生しました")
        }
        ForEach(loadLines, id: \.self) { line in
            Text(line)
        }
    }

    @ViewBuilder
    private var exclusionStatus: some View {
        if let last = model.data.lastScanAt {
            Text("前回の除外更新　\(last.formatted(date: .numeric, time: .shortened))")
            Text("Time Machine: 追加・再適用 \(model.data.lastScanNewCount) 件")
        } else {
            Text("除外対象はまだ更新していません")
        }
        Text(model.spotlightState.summary)
        if model.data.isPaused {
            Text("自動除外は停止中")
        }
        if !model.unreadableRoots.isEmpty {
            Text("⚠️ 読めないフォルダがあります（設定の「権限」）")
        }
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

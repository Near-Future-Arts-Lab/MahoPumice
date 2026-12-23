import SwiftUI

struct WorkSessionView: View {
    let session: WorkSession
    @State private var selection: Set<String> = []
    @State private var name = ""
    @State private var preset: WorkPreset?
    @State private var skipped = 0
    @State private var deleting = false
    @State private var confirming = false
    @State private var plan: [WorkTarget] = []

    private var busy: Bool { session.running || session.development.isBusy }
    private var chosen: [WorkTarget] { session.targets.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if busy {
                HStack {
                    ProgressView().controlSize(.small)
                    if session.running {
                        Text(session.result == nil ? "終了要求と前後の計測中…" : "再計測中…")
                    } else {
                        Text("開発環境を確認中…")
                    }
                }
            }
            if let result = session.result {
                WorkResultView(result: result) {
                    session.dismissResult()
                    Task { await session.refresh() }
                }
            } else {
                Text("通常終了するアプリと停止する開発環境を選んでください。選択内容をプリセットに保存して、次回も使えます。")
                    .foregroundStyle(.secondary)
                presetControls
                if let message = session.message { Text(message).foregroundStyle(.red) }
                if skipped > 0 {
                    Text("実行中の対象を一意に特定できない \(skipped) 件は選択しませんでした。").foregroundStyle(.orange)
                }
                List {
                    Section("アプリの通常終了") {
                        ForEach(session.apps) { app in choice(.app(app)) }
                    }
                    Section("開発環境の停止") {
                        SimulatorCheckRow(model: session.development)
                        ForEach(session.development.items) { item in choice(.development(item)) }
                        ForEach(session.development.warnings, id: \.self) { warning in
                            Text(warning).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.inset)
                Divider()
                HStack {
                    Text("\(chosen.count) 件選択中").monospacedDigit()
                    Button("選択解除") { selection.removeAll(); preset = nil; skipped = 0 }
                    Spacer()
                    Button("終了する対象を確認…") {
                        plan = chosen
                        confirming = !plan.isEmpty
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty)
                }
            }
        }
        .padding(20)
        .disabled(busy)
        .toolbar {
            ToolbarItemGroup {
                Button(session.result == nil ? "更新" : "要求後の負荷を再計測", systemImage: "arrow.clockwise") {
                    Task {
                        if session.result == nil {
                            await session.refresh()
                        } else {
                            await session.remeasure()
                        }
                    }
                }
                .disabled(busy)
                .help(session.result == nil ? "更新" : "要求後の負荷を再計測")
            }
        }
        .task { if session.result == nil { await session.refresh() } }
        .onChange(of: session.targets.map(\.id)) { _, ids in
            if !selection.isSubset(of: ids) || preset?.selection(in: session.targets) != selection {
                preset = nil
                skipped = 0
            }
            selection.formIntersection(ids)
        }
        .sheet(isPresented: $confirming) { confirmation }
    }

    private var presetControls: some View {
        HStack {
            Menu(preset?.name ?? "プリセットを選択") {
                ForEach(session.presets) { saved in
                    Button(saved.name) {
                        preset = saved
                        selection = saved.selection(in: session.targets)
                        skipped = saved.keys.count - selection.count
                    }
                }
            }
            .frame(maxWidth: 210)
            .disabled(session.presets.isEmpty)
            Button("プリセットを削除", systemImage: "trash") { deleting = true }
                .labelStyle(.iconOnly)
                .disabled(preset == nil)
                .confirmationDialog("「\(preset?.name ?? "")」を削除しますか？", isPresented: $deleting) {
                    Button("削除", role: .destructive) {
                        if let preset { session.delete(preset) }
                        preset = nil
                        skipped = 0
                    }
                }
            Spacer()
            TextField("新しいプリセット名", text: $name)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            Button("選択を保存") {
                if session.save(name: name, targets: chosen) {
                    preset = session.presets.last
                    skipped = 0
                    name = ""
                }
            }
            .disabled(!session.canSave || chosen.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func choice(_ target: WorkTarget) -> some View {
        Toggle(isOn: Binding(get: { selection.contains(target.id) }, set: { value in
            preset = nil
            skipped = 0
            if value { selection.insert(target.id) } else { selection.remove(target.id) }
        })) {
            targetLabel(target)
        }
        .toggleStyle(.checkbox)
    }

    private func targetLabel(_ target: WorkTarget) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(target.title).fontWeight(.medium)
            Text(target.detail).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("選択した \(plan.count) 件の作業を終了しますか？").font(.title3.bold())
            Text("開発環境の停止後、アプリに通常終了を要求します。接続中の処理や未保存の作業が失われることがあります。必要なファイルを先に保存してください。")
                .fixedSize(horizontal: false, vertical: true)
            List(plan) { targetLabel($0) }
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { confirming = false }
                    .keyboardShortcut(.cancelAction)
                Button("終了を要求", role: .destructive) {
                    let approved = plan
                    confirming = false
                    selection.removeAll()
                    preset = nil
                    skipped = 0
                    Task { await session.runConfirmed(approved) }
                }
                .disabled(busy)
            }
        }
        .padding(20)
        .frame(width: 560, height: 370)
    }
}

private struct WorkResultView: View {
    let result: WorkSession.Result
    let close: () -> Void

    var body: some View {
        let before = result.before, after = result.after
        VStack(alignment: .leading, spacing: 14) {
            Text("実行前後の負荷").font(.headline)
            GroupBox {
                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 10) {
                    GridRow {
                        Text("計測時刻")
                        Text("実行前　" + before.date.formatted(date: .omitted, time: .standard))
                        Text("要求後　" + after.date.formatted(date: .omitted, time: .standard))
                    }.bold()
                    row("CPU", before.cpuText, after.cpuText)
                    row("使用メモリ", before.usedMemory?.memorySize, after.usedMemory?.memorySize)
                    row("圧迫状態", before.pressure.label, after.pressure.label)
                    row("ディスク I/O", before.ioText, after.ioText)
                    row("空き容量", before.space?.free.diskSize, after.space?.free.diskSize)
                    row("熱状態", before.thermalText, after.thermalText)
                }
                .monospacedDigit().padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("CPU と I/O は各約1秒間の平均です。保存の確認待ちなどでアプリが残っている場合があります。")
                .font(.callout).foregroundStyle(.secondary)
            List(Array(result.messages.enumerated()), id: \.offset) { _, message in
                Text(message).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("対象の選択に戻る", action: close)
            }
        }
    }

    private func row(_ label: String, _ before: String?, _ after: String?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(before ?? "不明")
            Text(after ?? "不明")
        }
    }
}

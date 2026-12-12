import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettingsView(model: model)
                .tabItem { Label("一般", systemImage: "gearshape") }
            TargetSettingsView(model: model)
                .tabItem { Label("除外ルール", systemImage: "folder") }
            PermissionSettingsView(model: model)
                .tabItem { Label("権限", systemImage: "lock.shield") }
        }
        .padding()
        .frame(width: 620, height: 520)
        .disabled(model.isCleaningUp)
    }
}

// MARK: - 一般

private struct GeneralSettingsView: View {
    let model: AppModel
    @State private var isConfirmingRemoveAll = false

    var body: some View {
        Form {
            Section {
                Toggle("ログイン時に起動", isOn: Binding(
                    get: { model.isLoginItemEnabled },
                    set: { model.setLoginItem(enabled: $0) }
                ))
                Toggle("高負荷が続いたときに通知", isOn: Binding(
                    get: { model.health.enabled },
                    set: { value in Task { await model.health.configure(value) } }
                ))
                .disabled(model.health.requesting)
                if let error = model.health.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Picker("ホームの空き容量を通知", selection: Binding(
                    get: { model.disk.alerts.threshold },
                    set: { value in
                        Task { await model.disk.alerts.configure(value, free: model.disk.homeSpace?.free) }
                    }
                )) {
                    Text("オフ").tag(0)
                    ForEach(DiskSpaceAlerts.choices, id: \.self) { value in
                        Text("\(value) GB 未満").tag(value)
                    }
                }
                .disabled(model.disk.alerts.requesting)
                if let error = model.disk.alerts.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Text("CPU・メモリ圧迫・ディスク I/O・熱状態・空き容量は約5分、常駐プロセスの CPU 負荷は約10分続いた場合に通知します。空き容量は個別に設定できます。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Time Machine・Spotlight の除外") {
                Picker("自動除外の間隔", selection: Binding(
                    get: { model.data.settings.intervalMinutes },
                    set: { model.setInterval(minutes: $0) }
                )) {
                    ForEach(AppSettings.intervalChoices, id: \.self) { minutes in
                        Text(Self.intervalLabel(minutes)).tag(minutes)
                    }
                }
                if model.data.isPaused {
                    HStack {
                        Text("自動除外は停止中です")
                        Spacer()
                        Button("自動除外を再開") { Task { await model.resume() } }
                    }
                }
                Text("「除外ルール」で指定した場所とフォルダ名を使って、除外対象を定期的に更新します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("除外の一括解除") {
                Text("自動除外を止め、このユーザーがアプリで付けた Time Machine と Spotlight の除外を外します。「既存」の Time Machine 除外は残します。ほかのユーザーの管理対象が残っている間は、補助プログラムの登録を維持します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(model.isCleaningUp ? "除外を外しています…" : "このアプリが付けた除外をすべて外す…", role: .destructive) {
                    isConfirmingRemoveAll = true
                }
                .disabled(!model.canCleanUp)
            }

            ErrorListView(errors: model.errors)
        }
        .formStyle(.grouped)
        .confirmationDialog("このアプリが付けた除外をすべて外しますか？", isPresented: $isConfirmingRemoveAll) {
            Button("すべて外す", role: .destructive) {
                Task { await model.removeAllExclusions() }
            }
        } message: {
            Text("自動除外を止め、\(model.data.records.count) 件の記録を整理します。解除に失敗した項目は記録に残るので、もう一度お試しください。")
        }
    }

    static func intervalLabel(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) 分ごと" : "\(minutes / 60) 時間ごと"
    }
}

// MARK: - 除外ルール

private struct TargetSettingsView: View {
    let model: AppModel
    @State private var newName = ""
    @State private var nameError: String?
    /// 消す前に、自動で除外したフォルダの扱いを確かめている名前
    @State private var nameToRemove: String?

    var body: some View {
        Form {
            Section("除外対象を探す場所") {
                ForEach(model.data.settings.searchRoots, id: \.self) { root in
                    HStack {
                        Text(root.abbreviatedPath)
                        if model.unreadableRoots.contains(root) {
                            Text("読めません")
                                .foregroundStyle(.red)
                                .help("「権限」タブの案内を見てください")
                        }
                        Spacer()
                        Button("削除") { model.removeSearchRoot(root) }
                    }
                }
                Button("場所を追加…", action: chooseRoots)
            }

            Section {
                ForEach(model.data.settings.folderNames, id: \.self) { name in
                    HStack {
                        Text(name).monospaced()
                        Spacer()
                        Button("削除") { requestRemoval(of: name) }
                            // 探している途中だと、探した結果で記録が上書きされるので待ってもらう
                            .disabled(model.isScanning)
                    }
                }
                HStack {
                    TextField("フォルダ名", text: $newName, prompt: Text("フォルダ名（例: vendor）"))
                        .labelsHidden()
                        .onSubmit(addName)
                    Button("フォルダ名を追加", action: addName)
                }
                if let nameError {
                    Text(nameError).foregroundStyle(.red).font(.caption)
                }
            } header: {
                Text("除外するフォルダ名")
            } footer: {
                Text("名前が完全に一致したフォルダを Time Machine のバックアップから除外し、その中は探しません。Spotlight の除外が有効な場合は、名前が「.」で始まらないフォルダを検索からも除外します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "「\(nameToRemove ?? "")」を除外名から消します",
            isPresented: Binding(
                get: { nameToRemove != nil },
                set: { if !$0 { nameToRemove = nil } }
            ),
            presenting: nameToRemove
        ) { name in
            Button("\(model.autoExcludedRecords(named: name).count) 件の除外も外す") {
                Task { await model.removeFolderName(name, releaseExclusions: true) }
            }
            Button("名前だけ消す（除外は残す）") {
                Task { await model.removeFolderName(name, releaseExclusions: false) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { name in
            Text("この名前でアプリが自動で除外したフォルダが \(model.autoExcludedRecords(named: name).count) 件あります。除外も外すと Time Machine と Spotlight の対象に戻し、すぐ探し直して、中にある node_modules などを除外します。手動で追加したものと、もとから除外されていたものは残します。")
        }
    }

    /// 自動で除外したフォルダがある名前は、除外も外すかを確かめてから消す
    private func requestRemoval(of name: String) {
        if model.autoExcludedRecords(named: name).isEmpty {
            Task { await model.removeFolderName(name, releaseExclusions: false) }
        } else {
            nameToRemove = name
        }
    }

    private func addName() {
        nameError = model.addFolderName(newName)
        if nameError == nil {
            newName = ""
        }
    }

    private func chooseRoots() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "追加"
        panel.message = "除外対象のフォルダを探す場所を選んでください"
        guard panel.runModal() == .OK else { return }
        model.addSearchRoots(panel.urls)
    }
}

// MARK: - 権限

private struct PermissionSettingsView: View {
    let model: AppModel
    @State private var isChecking = false
    @State private var lastCheckedAt: Date?

    private static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    var body: some View {
        Form {
            Section("Spotlight の除外（補助プログラム）") {
                LabeledContent("状態", value: model.spotlightState.summary)
                spotlightGuidance
                HStack {
                    Button("状況をチェック") {
                        Task {
                            isChecking = true
                            // 許可がそろった時点で、次の探索を待たずに反映する
                            await model.syncSpotlight()
                            isChecking = false
                            lastCheckedAt = Date()
                        }
                    }
                    .disabled(isChecking)
                    // 状態が変わらなくても押したことがわかるよう、チェックした時刻を出す
                    if isChecking {
                        ProgressView().controlSize(.small)
                        Text("チェックしています…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let lastCheckedAt {
                        Text("チェックしました（\(lastCheckedAt.formatted(date: .omitted, time: .standard))）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !model.unreadableRoots.isEmpty {
                Section("除外対象の検索で読み取れなかった場所") {
                    ForEach(model.unreadableRoots, id: \.self) { root in
                        Text(root.abbreviatedPath)
                    }
                    Text("書類・デスクトップ・ダウンロード・iCloud Drive の中は、macOS の許可がないと読めません。フルディスクアクセスで MahoPumice を許可してから、アプリを開き直してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("フルディスクアクセスを開く") {
                        NSWorkspace.shared.open(Self.fullDiskAccessURL)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var spotlightGuidance: some View {
        switch model.spotlightState {
        case .notRegistered:
            Text("node_modules を Spotlight から外すには、root で動く補助プログラムを登録します。登録すると、システム設定の「ログイン項目」で許可を求められます。")
                .font(.caption)
            Button("補助プログラムを登録") {
                Task { await model.registerHelper() }
            }
        case .requiresApproval:
            Text("システム設定 > 一般 > ログイン項目と機能拡張 の「バックグラウンドでの実行を許可」で MahoPumice をオンにしてから、「状況をチェック」を押してください。")
                .font(.caption)
            Button("ログイン項目を開く") {
                SMAppService.openSystemSettingsLoginItems()
            }
        case .needsFullDiskAccess:
            // 補助プログラムのファイル読み取りは、macOS が本体の MahoPumice の許可として判定する
            Text("Spotlight の設定ファイルを読むには、MahoPumice へのフルディスクアクセスが要ります（補助プログラムは MahoPumice の許可で動きます）。\n1. 「フルディスクアクセスを開く」を押す\n2. 一覧の MahoPumice をオンにする（一覧にないときは + で アプリケーション の MahoPumice を追加）\n3. 「状況をチェック」を押す")
                .font(.caption)
                .textSelection(.enabled)
            Button("フルディスクアクセスを開く") {
                NSWorkspace.shared.open(Self.fullDiskAccessURL)
            }
        case .active:
            Text("node_modules などを Spotlight の除外リストに入れています。システム設定から手動で入れた除外は、「除外管理」で「システム設定」に切り替えて解除できます。")
                .font(.caption)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}

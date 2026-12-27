import AppKit
import SwiftUI

struct ExclusionManagementView: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("バックアップと検索", selection: $navigation.exclusionTab) {
                    Text("登録一覧").tag(ExclusionTab.records)
                    Text("ルール").tag(ExclusionTab.rules)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if navigation.exclusionTab == .records {
                    Picker("登録元", selection: $navigation.systemExclusions) {
                        Text("MahoPumice").tag(false)
                        Text("システム設定").tag(true)
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            if model.spotlightNeedsAttention || !model.unreadableRoots.isEmpty {
                HStack {
                    Label(model.spotlightNeedsAttention ? model.spotlightState.summary : "読み取れないフォルダがあります",
                          systemImage: "exclamationmark.triangle")
                    Button("権限を確認") { navigation.showSettings(.permissions) }
                }
                .padding(.horizontal, 20).padding(.top, 10)
            }

            switch navigation.exclusionTab {
            case .records:
                Group {
                    if navigation.systemExclusions {
                        SystemExclusionListView(model: model, filterText: navigation.exclusionFilter)
                    } else {
                        ExclusionListView(model: model, filterText: navigation.exclusionFilter)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .searchable(text: $navigation.exclusionFilter, placement: .toolbar, prompt: "パスで絞り込み")
            case .rules:
                ExclusionRulesView(model: model)
            }
            if !model.errors.isEmpty {
                ScrollView {
                    ErrorListView(errors: model.errors)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 80)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
        .disabled(model.isCleaningUp)
        .toolbar {
            if navigation.exclusionTab == .rules || !navigation.systemExclusions {
                ToolbarItem {
                    UpdateExclusionsButton(model: model)
                }
            }
        }
    }
}

private struct ExclusionRulesView: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation
    @State private var isConfirmingRemoveAll = false
    @State private var newName = ""
    @State private var nameError: String?
    /// 消す前に、自動で除外したフォルダの扱いを確かめている名前
    @State private var nameToRemove: String?

    var body: some View {
        Form {
            Section("自動除外") {
                Picker("自動除外の間隔", selection: Binding(
                    get: { model.data.settings.intervalMinutes },
                    set: { model.setInterval(minutes: $0) }
                )) {
                    ForEach(AppSettings.intervalChoices, id: \.self) { minutes in
                        Text(Self.intervalLabel(minutes)).tag(minutes)
                    }
                }
                if model.data.isPaused {
                    LabeledContent("自動更新は停止中です") {
                        Button("自動更新を再開") { Task { await model.resume() } }
                            .disabled(model.isScanning)
                    }
                } else {
                    Button("自動更新を停止") { model.pause() }
                        .disabled(model.isScanning)
                }
                Text("指定した場所とフォルダ名を使って除外対象を定期的に更新します。自動更新を止めても、設定済みの除外は残ります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("アクセス権を確認") { navigation.showSettings(.permissions) }
            }

            Section("除外対象を探す場所") {
                ForEach(model.data.settings.searchRoots, id: \.self) { root in
                    HStack {
                        Text(root.abbreviatedPath)
                        if model.unreadableRoots.contains(root) {
                            Text("読めません")
                                .foregroundStyle(.red)
                                .help("設定の「権限」の案内を見てください")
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

            Section("除外の一括解除") {
                Text("自動除外を止め、このユーザーがアプリで付けた Time Machine と Spotlight の除外を外します。「既存」の Time Machine 除外は残します。ほかのユーザーの管理対象が残っている間は、補助プログラムの登録を維持します。すべて外し終えると、root 権限が必要な機能はオフに戻ります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(model.isCleaningUp ? "除外を外しています…" : "このアプリが付けた除外をすべて外す…", role: .destructive) {
                    isConfirmingRemoveAll = true
                }
                .disabled(!model.canCleanUp)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("このアプリが付けた除外をすべて外しますか？", isPresented: $isConfirmingRemoveAll) {
            Button("すべて外す", role: .destructive) {
                Task { await model.removeAllExclusions() }
            }
        } message: {
            Text("自動除外を止め、\(model.data.records.count) 件の記録を整理します。解除に失敗した項目は記録に残るので、もう一度お試しください。")
        }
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

    static func intervalLabel(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) 分ごと" : "\(minutes / 60) 時間ごと"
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

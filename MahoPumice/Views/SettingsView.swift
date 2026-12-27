import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        VStack(alignment: .leading, spacing: 0) {
            Picker("設定", selection: $navigation.settingsTab) {
                Text("一般").tag(SettingsTab.general)
                Text("通知").tag(SettingsTab.notifications)
                Text("権限").tag(SettingsTab.permissions)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, 20)
            .padding(.top, 16)

            switch navigation.settingsTab {
            case .general:
                general
            case .notifications:
                notifications
            case .permissions:
                PermissionSettingsView(model: model)
                    .disabled(model.isCleaningUp)
            }
        }
    }

    private var general: some View {
        Form {
            Section("起動") {
                Toggle("ログイン時に起動", isOn: Binding(
                    get: { model.isLoginItemEnabled },
                    set: { model.setLoginItem(enabled: $0) }
                ))
            }
            if let error = model.loginItemError { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    private var notifications: some View {
        Form {
            Section("通知条件") {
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
            }
            Section("判定の目安") {
                LabeledContent("CPU 使用率", value: "90% 以上")
                LabeledContent("メモリ圧迫", value: "注意以上")
                LabeledContent("ディスク I/O", value: "読み書き合計 100 MB/s 以上")
                LabeledContent("熱状態", value: "「高い」以上")
                Text("上記の高負荷や指定した空き容量の不足が約5分続くと通知します。常駐プロセスは1コアの20%以上の負荷が約10分続くと通知します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 権限

private struct PermissionSettingsView: View {
    let model: AppModel
    @State private var isChecking = false
    @State private var lastCheckedAt: Date?
    @State private var isConsentPresented = false
    @State private var isConfirmingDisable = false

    private static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    var body: some View {
        Form {
            if model.isPrivilegedFeaturesEnabled {
                helperStatus
            }
            privilegedFeatures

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
        .sheet(isPresented: $isConsentPresented) {
            PrivilegedFeaturesConsentSheet(model: model)
        }
        .confirmationDialog("root 権限が必要な機能をオフに戻しますか？", isPresented: $isConfirmingDisable) {
            Button("オフに戻す", role: .destructive) {
                Task { await model.disablePrivilegedFeatures() }
            }
        } message: {
            Text("このアプリが付けた Spotlight の除外を外し、補助プログラムの登録を解除します。ほかのユーザーの管理対象が残っている間は、登録を維持します。Time Machine の除外と記録、「システム設定」側の除外は残ります。")
        }
    }

    private var privilegedFeatures: some View {
        Section("root 権限が必要な機能") {
            LabeledContent("状態", value: model.isPrivilegedFeaturesEnabled ? "オン" : "オフ")
            Text("Spotlight の除外と、「システム設定」側の除外（Spotlight・Time Machine）の一覧・追加・削除には、root で動く補助プログラムを使います。Time Machine の自動除外は、オフのままでも使えます。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.isPrivilegedFeaturesEnabled {
                Button(model.isCleaningUp ? "オフに戻しています…" : "オフに戻す…") { isConfirmingDisable = true }
                    .disabled(!model.canCleanUp)
            } else {
                Button("案内を読んでオンにする…") { isConsentPresented = true }
            }
            if model.keepsHelperRegistration {
                Text("ほかのユーザーの管理対象が残っているか、残っていないことを確認できなかったため、補助プログラムの登録は維持しています。登録はシステム設定の「ログイン項目と機能拡張」で確認できます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.privilegedFeaturesError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    private var helperStatus: some View {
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
    }

    @ViewBuilder
    private var spotlightGuidance: some View {
        switch model.spotlightState {
        case .off:
            EmptyView()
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
            Text("node_modules などを Spotlight の除外リストに入れています。システム設定から手動で入れた除外は、「バックアップと検索」の登録一覧で登録元を「システム設定」に切り替えて解除できます。")
                .font(.caption)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }
}

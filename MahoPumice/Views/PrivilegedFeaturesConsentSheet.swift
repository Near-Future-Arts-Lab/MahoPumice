import SwiftUI

/// root 権限が必要な機能をオンにする前の案内。同意するまでオンにできない
struct PrivilegedFeaturesConsentSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var hasAgreed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("root 権限が必要な機能をオンにしますか？")
                .font(.headline)
            Form {
                Section("root で動くプログラム") {
                    Text("Mac 全体の設定を変更できる root 権限で動く補助プログラム（MahoPumiceHelper）を登録します。必要なときに macOS が起動し、使い終わると終了します。")
                }
                Section("変更する内容") {
                    Text("・Spotlight の設定ファイルを書き換えて除外を追加・解除し、反映のために Spotlight を再起動します。再読み込みで負荷が上がることがあります。")
                    Text("・「システム設定」側の Spotlight と Time Machine の除外を読み取り、画面で操作したときに追加・削除します。")
                    Text("・どちらも Mac 全体の設定なので、ほかのユーザーにも影響します。")
                }
                Section("必要な許可") {
                    Text("・システム設定の「ログイン項目と機能拡張」で、MahoPumice のバックグラウンドでの実行を許可")
                    Text("・システム設定の「プライバシーとセキュリティ」で、MahoPumice にフルディスクアクセスを許可")
                }
                Section("ご利用にあたって") {
                    Text("macOS が公開していない設定ファイルを扱うため、macOS の更新などで正しく動かなくなる可能性があります。内容を理解したうえで、自己責任でご利用ください。あとから「設定」の「権限」でオフに戻せます。")
                }
            }
            .formStyle(.grouped)
            // 案内をスクロールしなくても、同意が必要なことがわかる位置に置く
            Toggle("内容を理解し、自己責任で使うことに同意します", isOn: $hasAgreed)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("同意してオンにする") {
                    dismiss()
                    Task { await model.enablePrivilegedFeatures() }
                }
                .disabled(!hasAgreed || model.isCleaningUp)
            }
        }
        .padding()
        .frame(width: 560, height: 720)
    }
}

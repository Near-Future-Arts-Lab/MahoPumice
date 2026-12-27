import SwiftUI

/// root 権限が必要な機能がオフのときに、有効化の案内（同意シート）へ進める欄。
/// オフは正常な状態なので、警告の色や記号は使わない
struct PrivilegedFeaturesInvitation: View {
    let model: AppModel
    let icon: String
    let title: String
    let message: String
    let buttonTitle: String
    let openConsent: () -> Void

    var body: some View {
        GroupBox {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(buttonTitle, action: openConsent)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.isCleaningUp)
            }
            .padding(8)
        }
    }
}

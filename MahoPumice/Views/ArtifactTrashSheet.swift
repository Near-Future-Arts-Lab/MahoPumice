import MahoPumiceKit
import SwiftUI

struct ArtifactTrashSheet: View {
    let items: [DiskCandidate]
    let busy: Bool
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(items.count) 件のフォルダをゴミ箱に移動しますか？").font(.headline)
            Text("フォルダの中身もすべて移動します。対象を使うアプリや開発サーバーを終了し、必要なファイルがないか確認してください。移動後に依存関係の再インストールや再ビルドが必要になることがあります。")
                .fixedSize(horizontal: false, vertical: true)
            List(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Text("\(item.kind.title) ・ \(item.bytes.diskSize)").foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
            HStack {
                Text("ゴミ箱は空にしません。").foregroundStyle(.secondary)
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("ゴミ箱に移動", role: .destructive, action: confirm)
                    .disabled(busy || items.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620, height: 410)
    }
}

import SwiftUI

struct ExclusionManagementView: View {
    private enum Source {
        case app, system
    }

    let model: AppModel
    @State private var source: Source = .app
    @State private var filterText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch source {
            case .app:
                ExclusionListView(model: model, filterText: filterText)
            case .system:
                SystemExclusionListView(model: model, filterText: filterText)
            }
            ErrorListView(errors: model.errors)
        }
        .padding()
        .frame(minWidth: 760, minHeight: 420)
        .disabled(model.isCleaningUp)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("登録元", selection: $source) {
                    Text("Maho Pumice").tag(Source.app)
                    Text("システム設定").tag(Source.system)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .searchable(text: $filterText, placement: .toolbar, prompt: "パスで絞り込み")
    }
}

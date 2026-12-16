import SwiftUI

struct MainWindow: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation
    @State private var detailState = DetailState()

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<AppPage?>(
                get: { navigation.page },
                set: { if let page = $0 { navigation.show(page) } }
            )) {
                Section("Mac の状態") {
                    item(.overview)
                    item(.memory)
                    item(.disk)
                    item(.residents)
                    item(.logs)
                }
                Section("アプリと開発環境") {
                    item(.development)
                    item(.finish)
                }
                Section("管理") { item(.exclusions) }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                Button { navigation.show(.settings) } label: {
                    Label(AppPage.settings.rawValue, systemImage: AppPage.settings.icon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(navigation.page == .settings ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(navigation.page == .settings ? .isSelected : [])
                .padding(10)
            }
            .disabled(model.session.running)
            .navigationSplitViewColumnWidth(min: 184, ideal: 210, max: 260)
        } detail: {
            detail
                .frame(minWidth: 680, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
                .navigationTitle(navigation.page == .exclusions ? "バックアップと検索の除外" : navigation.page.rawValue)
        }
        .environment(detailState)
    }

    private func item(_ page: AppPage) -> some View {
        Label(page.rawValue, systemImage: page.icon).tag(page)
    }

    @ViewBuilder private var detail: some View {
        switch navigation.page {
        case .overview: HealthOverview(model: model)
        case .memory: MemoryView(monitor: model.memory)
        case .disk: DiskUsageView(model: model)
        case .residents: ResidentView(processLoad: model.processLoad)
        case .logs: JetsamView()
        case .development: DevelopmentView(model: model.development)
        case .finish: WorkSessionView(session: model.session)
        case .exclusions: ExclusionManagementView(model: model)
        case .settings: SettingsView(model: model)
        }
    }
}

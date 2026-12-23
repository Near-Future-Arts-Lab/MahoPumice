import AppKit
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
                VStack(alignment: .leading, spacing: 2) {
                    Button(action: openActivityMonitor) {
                        HStack {
                            Label("アクティビティモニタ", systemImage: "chart.xyaxis.line")
                            Spacer()
                            Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .contentShape(Rectangle())
                    }
                    .help("アクティビティモニタを開く")
                    if let sample = model.health.latest {
                        Divider().padding(.vertical, 4)
                        SidebarStatus(sample: sample,
                                      lowSpace: sample.isLowOnSpace(threshold: model.disk.alerts.threshold))
                        Divider().padding(.vertical, 4)
                    }
                    Button { navigation.show(.settings) } label: {
                        Label(AppPage.settings.rawValue, systemImage: AppPage.settings.icon)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(navigation.page == .settings ? Color.accentColor.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(navigation.page == .settings ? .isSelected : [])
                }
                .buttonStyle(.plain)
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

    private func openActivityMonitor() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.open(url)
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

private struct SidebarStatus: View {
    let sample: HealthSnapshot
    let lowSpace: Bool

    var body: some View {
        VStack(spacing: 5) {
            row("CPU", symbol: "cpu", value: sample.cpuText, warning: HealthIssue.cpu.detected(in: sample))
            row("メモリの空き", symbol: AppPage.memory.icon, value: sample.freeMemory?.memorySize ?? "不明",
                warning: sample.pressure.isHigh)
            row("ディスクの空き", symbol: AppPage.disk.icon, value: sample.space?.free.diskSize ?? "不明",
                warning: lowSpace)
        }
        .font(.caption)
        .padding(.horizontal, 8)
    }

    private func row(_ title: String, symbol: String, value: String, warning: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(warning ? Color.orange : Color.blue)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI

struct DiagnosticsView: View {
    let model: AppModel
    @State private var page: Page? = .overview

    private enum Page: String, CaseIterable {
        case overview = "負荷の概要"
        case development = "開発環境"
        case residents = "常駐アプリ"
        case jetsam = "macOS 診断ログ"
        case finish = "作業終了"

        var icon: String {
            switch self {
            case .overview: "gauge.with.dots.needle.50percent"
            case .development: "terminal"
            case .residents: "rectangle.stack"
            case .jetsam: "doc.text.magnifyingglass"
            case .finish: "checklist"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, id: \.self, selection: $page) { item in
                Label(item.rawValue, systemImage: item.icon)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 250)
            .disabled(model.session.running)
        } detail: {
            Group {
                switch page ?? .overview {
                case .overview:
                    HealthOverview(model: model) { page = .residents }
                case .development:
                    DevelopmentView(model: model.session.development)
                case .residents:
                    ResidentView(processLoad: model.processLoad)
                case .jetsam:
                    JetsamView()
                case .finish:
                    WorkSessionView(session: model.session)
                }
            }
            .frame(minWidth: 730, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        }
    }
}

extension HealthSnapshot {
    var cpuText: String {
        cpuPercent.map { "\(Int($0.rounded()))%" } ?? "不明"
    }

    var thermalText: String {
        switch thermal {
        case .nominal: "正常"
        case .fair: "やや高い"
        case .serious: "高い"
        case .critical: "危険"
        @unknown default: "不明"
        }
    }

    var ioText: String {
        guard let io else { return "不明" }
        return "読込 \(Self.rate(io.read))　書込 \(Self.rate(io.write))"
    }

    private static func rate(_ bytes: Double) -> String {
        (bytes / 1_000_000).formatted(.number.precision(.fractionLength(1))) + " MB/s"
    }
}

private struct HealthOverview: View {
    let model: AppModel
    let showResidents: () -> Void
    @Environment(\.openWindow) private var openWindow
    private var monitor: HealthMonitor { model.health }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("負荷の概要").font(.title2.bold())
                Spacer()
                if let sample = monitor.latest {
                    Text(sample.date.formatted(date: .omitted, time: .standard) + " 計測")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Button(monitor.refreshing ? "計測中…" : "今すぐ計測", systemImage: "arrow.clockwise") {
                    Task { await monitor.refresh() }
                }
                .disabled(monitor.refreshing)
                .keyboardShortcut("r")
            }
            if let sample = monitor.latest {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        metrics(sample)
                        HStack {
                            Button("常駐アプリを確認", action: showResidents)
                            Button("メモリ診断を開く") { openWindow(id: WindowID.memory) }
                            Button("ディスク使用量を開く") { openWindow(id: WindowID.disk) }
                        }
                        Divider()
                        HStack {
                            Text("通知").font(.headline)
                            Text(monitor.enabled ? "高負荷を通知" : "高負荷の通知はオフ")
                            Text(model.disk.alerts.threshold > 0 ? "空き容量 \(model.disk.alerts.threshold) GB 未満" : "空き容量の通知はオフ")
                            Spacer()
                            Button("通知設定…") { openWindow(id: WindowID.settings) }
                        }
                        Text("判定の目安は CPU 90%以上、メモリ圧迫が注意以上、読み書き合計 100 MB/s 以上、熱状態が「高い」以上です。約1分ごとの計測で5分以上続いたときに通知します。常駐プロセスは1コアの20%以上が10分以上続いたときが対象です。")
                            .font(.callout).foregroundStyle(.secondary)
                        if let error = monitor.error ?? model.disk.alerts.error {
                            Text(error).foregroundStyle(.red)
                        }
                    }
                    .padding(.trailing, 4)
                }
            } else {
                ProgressView("計測中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .task { if monitor.latest == nil { await monitor.refresh() } }
    }

    private func metrics(_ sample: HealthSnapshot) -> some View {
        let threshold = model.disk.alerts.threshold
        let low = sample.space.map { $0.free < Int64(threshold) * 1_000_000_000 } ?? false
        let seconds = Int(sample.interval.rounded())
        return GroupBox {
            VStack(spacing: 10) {
                metric("CPU", "cpu", sample.cpuText, "全コアの平均・直近約\(seconds)秒", issue: .cpu, sample: sample)
                Divider()
                metric("メモリ", "memorychip", "\(sample.pressure.label)　\(sample.usedMemory?.memorySize ?? "不明")",
                       "圧迫状態と使用量の概算", issue: .memory, sample: sample)
                Divider()
                metric("ディスク I/O", "arrow.up.arrow.down", sample.ioText,
                       "取得できた全ドライブ・直近約\(seconds)秒", issue: .io, sample: sample)
                Divider()
                metric("空き容量", "internaldrive", sample.space.map { "\($0.free.diskSize) / \($0.total.diskSize)" } ?? "不明",
                       "ホームがあるディスク", issue: nil, sample: sample, low: low)
                Divider()
                metric("熱状態", "thermometer.medium", sample.thermalText, "macOS による判定", issue: .thermal, sample: sample)
            }
            .padding(10)
        }
    }

    private func metric(_ title: String, _ icon: String, _ value: String, _ detail: String,
                        issue: HealthIssue?, sample: HealthSnapshot, low: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if low || issue?.detected(in: sample) == true {
                Label(issue.map(monitor.sustained.contains) == true ? "継続中" : "注意", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            Text(value).font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
        }
    }
}

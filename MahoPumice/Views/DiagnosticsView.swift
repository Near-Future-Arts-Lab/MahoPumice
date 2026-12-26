import SwiftUI

extension HealthSnapshot {
    var cpuText: String {
        cpuPercent.map { "\(Int($0.rounded()))%" } ?? "不明"
    }

    /// 使用メモリの概算を搭載量から引いた値。ファイルキャッシュなど、すぐに再利用できる領域も空きに含む。
    var freeMemory: Int64? {
        usedMemory.map { max(0, Int64(ProcessInfo.processInfo.physicalMemory) - $0) }
    }

    func isLowOnSpace(threshold: Int) -> Bool {
        threshold > 0 && (space.map { $0.free < Int64(threshold) * 1_000_000_000 } ?? false)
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

struct HealthOverview: View {
    let model: AppModel
    @Environment(AppNavigation.self) private var navigation
    private var monitor: HealthMonitor { model.health }
    private var threshold: Int { model.disk.alerts.threshold }

    var body: some View {
        Group {
            if let sample = monitor.latest {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        notices(sample)
                        resources(sample)
                        systemDetails(sample)
                        if let error = monitor.error ?? model.disk.alerts.error {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                    }
                    .padding(24)
                }
            } else {
                ProgressView("計測中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            // macOS 26 以降は隣り合う項目が1つのボタンのような背景にまとめられるため、日時だけ背景から外す。
            if #available(macOS 26.0, *) {
                ToolbarItem { lastMeasured }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem { lastMeasured }
            }
            ToolbarItem {
                Button(monitor.refreshing ? "計測中…" : "今すぐ計測", systemImage: "arrow.clockwise") {
                    Task { await monitor.refresh() }
                }
                .help("今すぐ計測")
                .disabled(monitor.refreshing)
                .keyboardShortcut("r")
            }
        }
        .task { if monitor.latest == nil { await monitor.refresh() } }
    }

    @ViewBuilder
    private var lastMeasured: some View {
        if let date = monitor.latest?.date {
            Text("最終計測 " + date.formatted(date: .omitted, time: .standard))
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func lowSpace(_ sample: HealthSnapshot) -> Bool {
        sample.isLowOnSpace(threshold: threshold)
    }

    @ViewBuilder
    private func notices(_ sample: HealthSnapshot) -> some View {
        let issues = HealthIssue.allCases.filter { $0.detected(in: sample) }
        if lowSpace(sample) || !issues.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if lowSpace(sample) {
                    Button {
                        navigation.show(.disk)
                    } label: {
                        HStack {
                            Label("空き容量が \(threshold) GB を下回っています。", systemImage: "exclamationmark.triangle")
                            Spacer()
                            Text("ディスクを確認")
                            Image(systemName: "chevron.right")
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(issues, id: \.self) { issue in
                    let status = monitor.sustained.contains(issue) ? "継続中" : "注意"
                    Label("\(status)　\(issue.rawValue)", systemImage: "exclamationmark.triangle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func resources(_ sample: HealthSnapshot) -> some View {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        return VStack(alignment: .leading, spacing: 10) {
            Text("リソース").font(.headline)
            GroupBox {
                HStack(spacing: 0) {
                    ResourceGauge(title: "CPU 使用率", symbol: "cpu", value: sample.cpuText,
                                  fraction: sample.cpuPercent.map { $0 / 100 },
                                  warning: HealthIssue.cpu.detected(in: sample))
                    Divider()
                    Button { navigation.show(.memory) } label: {
                        ResourceGauge(title: "メモリ使用量", symbol: "memorychip",
                                      value: sample.usedMemory?.memorySize ?? "不明", total: total.memorySize,
                                      free: sample.freeMemory?.memorySize ?? "不明",
                                      fraction: sample.usedMemory.map { Double($0) / Double(total) },
                                      warning: sample.pressure.isHigh)
                    }
                    Divider()
                    Button { navigation.show(.disk) } label: {
                        ResourceGauge(title: "ディスク使用量", symbol: "internaldrive",
                                      value: sample.space.map { max(0, $0.total - $0.free).diskSize } ?? "不明",
                                      total: sample.space?.total.diskSize ?? "不明",
                                      free: sample.space?.free.diskSize ?? "不明",
                                      fraction: sample.space.map { Double(max(0, $0.total - $0.free)) / Double($0.total) },
                                      warning: lowSpace(sample))
                    }
                }
                .buttonStyle(.plain)
                .padding(.vertical, 10)
                .help("CPU は全コアの直近約\(Int(sample.interval.rounded()))秒の平均、メモリは概算、ディスクはホームがあるボリュームです。円グラフは使用率を示します。")
            }
        }
    }

    private var exclusionStatus: String {
        if model.isCleaningUp { return "解除中" }
        if model.isScanning { return "更新中" }
        if !model.errors.isEmpty || !model.unreadableRoots.isEmpty || model.spotlightNeedsAttention {
            return model.data.isPaused ? "停止中・要確認" : "要確認"
        }
        if model.data.isPaused { return "停止中" }
        guard let date = model.data.lastScanAt else { return "未更新" }
        return date.formatted(date: .numeric, time: .shortened) + " 更新済み"
    }

    private var residentStatus: String {
        switch model.processLoad {
        case .measuring: "計測中…"
        case .failed(let message): "計測失敗　" + message
        case .measured(_, let sustained): sustained.isEmpty ? "継続した高負荷なし" : "高負荷が継続中　\(sustained.count) 件"
        }
    }

    private func systemDetails(_ sample: HealthSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("システムと自動処理").font(.headline)
            GroupBox {
                VStack(spacing: 0) {
                    detail("メモリ圧迫", sample.pressure.label) { navigation.show(.memory) }
                    Divider()
                    detail("熱状態", sample.thermalText)
                    Divider()
                    detail("ディスク I/O", sample.ioText)
                    Divider()
                    detail("ホームの空き容量", sample.space?.free.diskSize ?? "不明") { navigation.show(.disk) }
                    Divider()
                    detail("常駐アプリ", residentStatus) { navigation.show(.residents) }
                    Divider()
                    detail("バックアップと検索の自動除外", exclusionStatus) { navigation.show(.exclusions) }
                    Divider()
                    let load = monitor.enabled ? "高負荷を通知" : "高負荷はオフ"
                    let space = threshold > 0 ? "空き容量 \(threshold) GB 未満" : "空き容量はオフ"
                    detail("通知", "\(load)　\(space)") { navigation.showSettings(.notifications) }
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ title: String, _ value: String, action: (() -> Void)? = nil) -> some View {
        let row = HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
            if action != nil {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .contentShape(Rectangle())

        if let action {
            Button(action: action) { row }.buttonStyle(.plain)
        } else {
            row
        }
    }
}

private struct ResourceGauge: View {
    let title: String
    let symbol: String
    let value: String
    var total: String?
    var free: String?
    let fraction: Double?
    let warning: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.15), lineWidth: 5)
                if let fraction, fraction.isFinite {
                    Circle().trim(from: 0, to: min(1, max(0, fraction)))
                        .stroke(lineWidth: 5)
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: symbol).font(.title2)
            }
            .frame(width: 50, height: 50)
            .foregroundStyle(warning ? Color.orange : Color.blue)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title)
                    if total != nil { Image(systemName: "chevron.right").font(.caption) }
                }
                .foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) { amounts }
                    VStack(alignment: .leading, spacing: 1) { amounts }
                }
                .monospacedDigit()
                if let free {
                    Text("空き容量 " + free)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var amounts: some View {
        Text(value).font(.title2).fixedSize()
        if let total {
            Text("/ " + total).foregroundStyle(.secondary).font(.callout).fixedSize()
        }
    }
}

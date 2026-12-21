import Charts
import SwiftUI

enum MemoryMetric: Hashable {
    case used, compressed, swap, application(String)

    func bytes(at point: MemoryPoint) -> Int64? {
        switch self {
        case .used: point.used
        case .compressed: point.compressed
        case .swap: point.swap
        case .application(let name): point.apps[name]
        }
    }
}

struct MemoryHistoryView: View {
    let history: MemoryHistory
    let latest: MemorySnapshot?
    @Binding var metric: MemoryMetric
    @Environment(DetailState.self) private var detail

    // 手動で再計測した結果は、保存を間引く時間帯でもグラフの末尾へ反映する。
    private var points: [MemoryPoint] {
        guard let last = history.points.last, let latest, latest.date > last.date else { return history.points }
        return history.points + [MemoryPoint(latest, incident: false)]
    }

    private struct Sample: Identifiable {
        let point: MemoryPoint
        let bytes: Int64
        let segment: Int
        var id: Date { point.date }
    }

    private func samples(_ points: [MemoryPoint], since start: Date) -> [Sample] {
        var result: [Sample] = []
        var segment = 0
        for point in points where point.date >= start {
            guard let bytes = metric.bytes(at: point) else {
                segment += 1
                continue
            }
            if let previous = result.last, point.date.timeIntervalSince(previous.id) > MemoryHistory.maximumGap {
                segment += 1
            }
            result.append(Sample(point: point, bytes: bytes, segment: segment))
        }
        return result
    }

    private func names(_ points: [MemoryPoint]) -> [String] {
        var apps: Set<String> = []
        for point in points { apps.formUnion(point.apps.keys) }
        if case .application(let name) = metric { apps.insert(name) }
        return apps.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        @Bindable var detail = detail
        let points = self.points
        let end = points.last?.date ?? Date()
        let start = end.addingTimeInterval(-Double(detail.historyDays) * 86_400)
        let values = samples(points, since: start)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("使用量", selection: $metric) {
                    Text("使用中（概算）").tag(MemoryMetric.used)
                    Text("圧縮").tag(MemoryMetric.compressed)
                    Text("スワップ").tag(MemoryMetric.swap)
                    Divider()
                    ForEach(names(points), id: \.self) { name in
                        Text(name).tag(MemoryMetric.application(name))
                    }
                }.frame(maxWidth: 320)
                Spacer()
                Picker("期間", selection: $detail.historyDays) {
                    Text("24時間").tag(1)
                    Text("7日間").tag(7)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if let last = values.last {
                // 履歴がまだ短いときは、数分間のデータが 7 日幅の右端で重ならないようにする。
                let recorded = max(900, end.timeIntervalSince(values[0].id))
                let lower = max(start, end.addingTimeInterval(-recorded))
                Plot(values: values, last: last, start: lower, end: end)
                    .id(metric)
            } else {
                ContentUnavailableView("この期間の記録がありません", systemImage: "chart.xyaxis.line",
                                       description: Text("計測時の使用量が上位30件に入ったアプリを記録します。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
    }

    // グラフ上のカーソルを動かすたびに全履歴からメニューを作り直さない。
    private struct Plot: View {
        let values: [Sample]
        let last: Sample
        let start: Date
        let end: Date
        @State private var selection: Date?

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                let chosen = selection.flatMap { date in
                    values.min { abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date)) }
                } ?? last
                HStack {
                    Text(chosen.id.formatted(date: .abbreviated, time: .shortened))
                    Text(chosen.bytes.memorySize).font(.headline).monospacedDigit()
                    Spacer()
                    Text("期間内の最大 \((values.map(\.bytes).max() ?? 0).memorySize)").foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(values) { sample in
                        let x = PlottableValue.value("計測日時", sample.id)
                        let y = PlottableValue.value("使用量（GB）", Double(sample.bytes) / 1_073_741_824)
                        LineMark(x: x, y: y, series: .value("区間", sample.segment))
                            .foregroundStyle(Color.accentColor)
                        if sample.point.incident || values.count < 50 || sample.id == chosen.id {
                            PointMark(x: x, y: y)
                                .foregroundStyle(sample.point.incident ? sample.point.pressure.color : Color.accentColor)
                        }
                    }
                    RuleMark(x: .value("選択日時", chosen.id))
                        .foregroundStyle(.secondary.opacity(0.4))
                }
                .chartXScale(domain: start...end, range: .plotDimension(startPadding: 6, endPadding: 6))
                .chartYAxisLabel("GB")
                .chartXSelection(value: $selection)
                .frame(minHeight: 105)
                Divider()
                MemoryPointSummary(point: chosen.point)
                Text(values.count == 1
                     ? "記録はまだ1件です。計測が進むと、ここに使用量の推移が表示されます。"
                     : "グラフ上で時刻を選ぶと、その時点の内訳を確認できます。圧迫時の点は橙・赤、未計測の区間は空白です。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onChange(of: start) { selection = nil }
        }
    }
}

struct MemoryIncidentsView: View {
    let history: MemoryHistory
    @State private var selectedDate: Date?

    var body: some View {
        let events = history.points.filter(\.incident).reversed()
        if let selected = events.first(where: { $0.date == selectedDate }) ?? events.first {
            HSplitView {
                List(selection: Binding(get: { selected.date as Date? }, set: { selectedDate = $0 })) {
                    ForEach(events) { event in
                        HStack {
                            Label(event.pressure.label, systemImage: event.pressure.symbol)
                                .foregroundStyle(event.pressure.color)
                            Spacer()
                            Text(event.date.formatted(date: .abbreviated, time: .standard))
                        }.padding(.vertical, 5).tag(event.date)
                    }
                }
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 430)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(selected.date.formatted(date: .long, time: .standard)).font(.title3.bold())
                        MemoryPointSummary(point: selected, limit: 30)
                        Text("この時刻に使用量が多かったアプリです。使用量の順位だけで圧迫の原因は特定できません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(20)
                }
            }
        } else {
            ContentUnavailableView("圧迫時の記録はありません", systemImage: "memorychip",
                                   description: Text("MahoPumice の起動中にメモリプレッシャーが注意・危険になると、その時点の上位アプリを記録します。"))
        }
    }
}

private struct MemoryPointSummary: View {
    let point: MemoryPoint
    var limit = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(point.pressure.label, systemImage: point.pressure.symbol).foregroundStyle(point.pressure.color)
                Spacer()
                Text("使用中 \(point.used?.memorySize ?? "不明")　圧縮 \(point.compressed?.memorySize ?? "不明")　スワップ \(point.swap?.memorySize ?? "不明")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(point.apps.sorted { $0.value > $1.value }.prefix(limit), id: \.key) { name, bytes in
                LabeledContent(name, value: bytes.memorySize).monospacedDigit()
            }
        }
    }
}

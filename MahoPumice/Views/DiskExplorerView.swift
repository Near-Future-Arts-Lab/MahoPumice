import MahoPumiceKit
import SwiftUI

private extension DiskCategory {
    var color: Color {
        switch self {
        case .documents: .pink
        case .code: .indigo
        case .tools: .cyan
        case .cache: .yellow
        case .sdk: .blue
        case .models: .purple
        case .apps: .teal
        case .other: .gray
        }
    }
}

struct DiskExplorerView: View {
    let model: AppModel
    let report: DiskReport
    @Binding var trail: [DiskFolder]
    @Environment(DetailState.self) private var detail
    @State private var pendingExclusion: String?
    @Environment(AppNavigation.self) private var navigation

    private var folder: DiskFolder { trail.last ?? report.root }

    var body: some View {
        @Bindable var detail = detail
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("上の階層", systemImage: "chevron.left") { trail.removeLast() }
                    .labelStyle(.iconOnly)
                    .disabled(trail.isEmpty)
                Menu {
                    ForEach(Array(([report.root] + trail).enumerated()), id: \.offset) { index, parent in
                        Button(parent.path.abbreviatedPath) { trail = Array(trail.prefix(index)) }
                    }
                } label: {
                    Label(folder.name, systemImage: "folder")
                        .lineLimit(1)
                }
                .fixedSize(horizontal: false, vertical: true)
                .help(folder.path)
                Text(folder.bytes.diskSize).monospacedDigit().fixedSize()
                Spacer()
                Button("Finder") { revealInFinder(folder.path) }
                Menu("バックアップと検索の除外", systemImage: "folder.badge.minus") {
                    exclusionAction(folder.path)
                    Button("バックアップと検索の除外を開く", action: showRecords)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("バックアップと検索の除外")
                Picker("表示", selection: $detail.diskList) {
                    Image(systemName: "rectangle.split.2x2").accessibilityLabel("ツリーマップ").tag(false)
                    Image(systemName: "list.bullet").accessibilityLabel("一覧").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if folder.children.isEmpty {
                ContentUnavailableView {
                    Label("表示できる下位フォルダがありません", systemImage: "folder")
                } description: {
                    Text("直下のファイルや小さなフォルダは合計に含まれます。")
                } actions: {
                    if !trail.isEmpty {
                        Button("このフォルダを詳しくスキャン") { model.scanDisk(URL(fileURLWithPath: folder.path)) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if detail.diskList {
                List {
                    ForEach(folder.children) { child in
                        HStack {
                            Button(child.name) { trail.append(child) }.buttonStyle(.link)
                            Spacer()
                            Text(child.bytes.diskSize).monospacedDigit()
                            Button("Finder") { revealInFinder(child.path) }
                        }
                    }
                    if folder.otherBytes > 0 {
                        LabeledContent("その他・直下のファイル", value: folder.otherBytes.diskSize)
                    }
                }
                .listStyle(.inset)
            } else {
                treemap
                HStack {
                    Picker("色分け", selection: $detail.byCandidate) {
                        Text("カテゴリ").tag(false)
                        Text("整理候補").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Text("クリックで下の階層を表示")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                legend
            }
        }
        .padding()
        .confirmationDialog(
            "このフォルダをバックアップから除外しますか？",
            isPresented: Binding(get: { pendingExclusion != nil }, set: { if !$0 { pendingExclusion = nil } }),
            presenting: pendingExclusion
        ) { path in
            Button("除外に追加") {
                Task {
                    guard !model.isScanning, !model.isCleaningUp else {
                        model.disk.message = "除外処理が終わってからもう一度お試しください。"
                        return
                    }
                    await model.addManual([URL(fileURLWithPath: path)])
                    if navigation.page == .disk { showRecords() }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { path in
            Text("\(path)\nこのフォルダ全体を Time Machine のバックアップから除外します。Spotlight の除外が有効な場合は、名前が「.」で始まらないフォルダを検索からも除外します。")
        }
    }

    private func showRecords() {
        navigation.exclusionTab = .records
        navigation.systemExclusions = false
        navigation.exclusionFilter = ""
        navigation.show(.exclusions)
    }

    @ViewBuilder
    private func exclusionAction(_ path: String) -> some View {
        if model.data.records.contains(where: { $0.path == path }) {
            Text("Time Machine のバックアップから除外中")
        } else if model.disk.isRestored {
            Text("追加するには再スキャンしてください")
        } else if path != "/", path != NSHomeDirectory() {
            Button("バックアップから除外…") { pendingExclusion = path }
                .disabled(model.isScanning || model.isCleaningUp)
        }
    }

    private var treemap: some View {
        let current = folder
        let sizes = current.children.map(\.bytes) + (current.otherBytes > 0 ? [current.otherBytes] : [])
        return GeometryReader { proxy in
            let rects = TreemapLayout.rectangles(for: sizes, in: proxy.size)
            ZStack(alignment: .topLeading) {
                ForEach(rects.indices, id: \.self) { index in
                    let rect = rects[index]
                    if rect.width > 3 && rect.height > 3 {
                        let child = index < current.children.count ? current.children[index] : nil
                        tile(child, bytes: sizes[index], rect: rect)
                            .frame(width: rect.width - 3, height: rect.height - 3)
                            .clipped()
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }

    private func tile(_ child: DiskFolder?, bytes: Int64, rect: CGRect) -> some View {
        let name = child?.name ?? "その他・直下のファイル"
        let category = child?.category ?? .other
        let path = child?.path ?? folder.path
        let candidates = report.candidates.filter { candidate in
            if candidate.path == path || path.hasPrefix(candidate.path + "/") { return true }
            guard candidate.path.hasPrefix(path + "/") else { return false }
            if child != nil { return true }
            return !folder.children.contains { candidate.path == $0.path || candidate.path.hasPrefix($0.path + "/") }
        }
        let amount = min(bytes, candidates.reduce(0) { $0 + $1.bytes })
        let mark: Color = candidates.contains { $0.kind.needsReview } ? .orange : .green
        let color = detail.byCandidate ? (amount > 0 ? mark : .gray) : category.color
        let hint = amount > 0 ? " ・ 整理候補 \(amount.diskSize)" : ""
        return Button {
            if let child { trail.append(child) } else { revealInFinder(path) }
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(color.opacity(0.26))
                    .overlay(alignment: .top) {
                        if amount > 0 { Rectangle().fill(mark).frame(height: 3) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                if rect.width > 54 && rect.height > 28 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.callout.weight(.semibold)).truncationMode(.middle)
                        if rect.height > 50 { Text(bytes.diskSize).font(.caption).monospacedDigit() }
                        if rect.height > 75 && rect.width > 132 && amount > 0 {
                            Text("候補 \(amount.diskSize)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .padding(8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name)　\(bytes.diskSize)")
        .help("\(name)　\(bytes.diskSize) ・ \(category.rawValue)\(hint)\n\(path.abbreviatedPath)")
        .contextMenu {
            Button("Finder で表示") { revealInFinder(path) }
            if child != nil {
                Button("ここを詳しくスキャン") { model.scanDisk(URL(fileURLWithPath: path)) }
                exclusionAction(path)
            }
        }
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), alignment: .leading)], alignment: .leading) {
            if detail.byCandidate {
                key("再生成できる候補", .green)
                key("要確認", .orange)
                key("その他", .gray)
            } else {
                ForEach(DiskCategory.allCases, id: \.self) { category in key(category.rawValue, category.color) }
            }
        }
    }

    private func key(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).font(.caption)
        }
    }
}

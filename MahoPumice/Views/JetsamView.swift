import SwiftUI

struct JetsamView: View {
    @State private var result = JetsamLogReader.Result()
    @Environment(DetailState.self) private var detail
    @State private var loading = true
    @State private var refreshID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("この Mac に残っている JetsamEvent から、MahoPumice の起動前も含めて終了理由とメモリ使用量を確認できます。")
                .foregroundStyle(.secondary)
            if result.unreadable > 0 || result.invalid > 0 {
                Label("読み取れないファイル・フォルダ \(result.unreadable) 件、形式不明または 8 MiB を超えるログ \(result.invalid) 件を除きました。",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if loading {
                ProgressView("診断ログを解析中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let current = result.reports.first(where: { $0.id == detail.selectedLog }) ?? result.reports.first {
                HSplitView {
                    List(selection: Binding(get: { current.id as URL? }, set: { detail.selectedLog = $0 })) {
                        ForEach(result.reports) { report in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(report.date?.formatted(date: .abbreviated, time: .standard) ?? "日時不明")
                                    .monospacedDigit()
                                Text(report.terminations.first?.name ?? "終了対象不明")
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.vertical, 4)
                            .tag(report.id)
                        }
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 190, idealWidth: 210, maxWidth: 300)
                    JetsamDetail(report: current)
                        .frame(minWidth: 390)
                        .id(current.id)
                }
            } else {
                ContentUnavailableView("解析できる JetsamEvent がありません", systemImage: "doc.text.magnifyingglass",
                    description: Text("macOS がログを残していない場合や、読み取り権限がない場合は表示できません。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(result.truncated ? "更新日時が新しい 50 件を対象にしています。" : "ユーザとシステムの DiagnosticReports（Retired を含む）を参照します。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .toolbar {
            ToolbarItemGroup {
                Button("更新", systemImage: "arrow.clockwise") { refreshID = UUID() }
                    .disabled(loading)
                    .help("更新")
            }
        }
        .task(id: refreshID) {
            loading = true
            let latest = await JetsamLogReader().read()
            guard !Task.isCancelled else { return }
            result = latest
            loading = false
        }
    }
}

private struct JetsamDetail: View {
    let report: JetsamReport

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                Text(report.date?.formatted(date: .long, time: .standard) ?? "日時不明").font(.title3.bold())
                Text("終了したプロセスと理由").font(.headline)
                if report.terminations.isEmpty {
                    Text("終了理由は記録されていません。").foregroundStyle(.secondary)
                }
                ForEach(report.terminations) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name).bold()
                            if let coalition = item.coalition {
                                Text("グループ \(String(coalition))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("\(item.cause.rawValue)（\(item.reason)）")
                        if item.cause == .limit {
                            Text("個別上限の超過だけでは、Mac 全体がメモリ不足だったとは判断できません。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Text("当時のメモリ使用量が多いグループ").font(.headline)
                Text("同じグループ番号のプロセスを合算し、使用量が最大のプロセス名で表示します。番号がない場合は個別に表示します。順位だけでは原因を特定できません。")
                    .font(.caption).foregroundStyle(.secondary)
                if report.missingUsage > 0 {
                    Text("使用量が不明の \(report.missingUsage) プロセスは集計対象外です。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if report.groups.isEmpty {
                    Text("使用量の記録がありません。").foregroundStyle(.secondary)
                }
                ForEach(report.groups) { group in
                    LabeledContent {
                        Text(group.bytes?.memorySize ?? "\(group.pages) ページ").monospacedDigit()
                    } label: {
                        Text(group.name).lineLimit(1).truncationMode(.middle)
                        if let coalition = group.coalition {
                            Text("グループ \(String(coalition))　\(group.count) プロセス")
                        }
                    }
                }
                Text(report.id.lastPathComponent).font(.caption).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

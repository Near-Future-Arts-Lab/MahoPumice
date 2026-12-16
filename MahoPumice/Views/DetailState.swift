import SwiftUI

// 画面を移動しても表示条件と実行結果を保つ。停止・削除の確認対象は各画面内だけで管理する。
@MainActor
@Observable
final class DetailState {
    enum MemoryPage { case usage, history, incidents }
    var memoryPage = MemoryPage.usage
    var metric = MemoryMetric.used
    var selectedApp: String?
    var aiOnly = false
    var memoryQuery = ""
    var terminationResults: [String] = []
    var historyDays = 1
    var residentSection = ResidentItem.Kind.login
    var selectedLog: URL?
    var developmentResults: [String] = []
    var showingCandidates = false
    var candidateQuery = ""
    var diskList = false
    var byCandidate = false
    var folderPath: String?
    var scannedAt: Date?
}

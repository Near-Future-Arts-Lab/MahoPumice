import Foundation
import MacMainteKit

struct ScanOutcome: Sendable {
    var records: [ExclusionRecord]
    var ignored: [IgnoredFolder]
    var newCount: Int
    var unreadableRoots: [String]
    var failures: [String]
}

/// 探して、記録と突き合わせ、Time Machine の除外を付けるまで。メインスレッドの外で動かす
enum ScanPipeline {
    static func run(settings: AppSettings, records: [ExclusionRecord], ignored: [IgnoredFolder], homeDirectory: String) -> ScanOutcome {
        let scanner = FolderScanner(
            targetNames: Set(settings.folderNames),
            skippedPaths: [homeDirectory + "/Library", homeDirectory + "/.Trash"]
        )
        let result = scanner.scan(roots: settings.searchRoots)
        let plan = ScanReconciler.reconcile(
            found: result.found,
            records: records,
            ignored: ignored,
            now: Date(),
            exists: { FileManager.default.fileExists(atPath: $0) },
            isExcludedFromBackup: BackupExclusion.isExcluded
        )

        var newRecords = plan.records
        var failures: [String] = []
        for path in plan.pathsToExclude {
            do {
                try BackupExclusion.setExcluded(path, true)
            } catch {
                // 付けられなかったものは記録に残さず、次の探索でもう一度試す
                failures.append("\(path): \(error.localizedDescription)")
                newRecords.removeAll { $0.path == path }
            }
        }

        return ScanOutcome(
            records: newRecords,
            ignored: plan.ignored,
            newCount: plan.pathsToExclude.count - failures.count,
            unreadableRoots: result.unreadableRoots,
            failures: failures
        )
    }
}

import Foundation
import MahoPumiceKit

struct ScanOutcome: Sendable {
    var records: [ExclusionRecord]
    var ignored: [IgnoredFolder]
    var newCount: Int
    var unreadableRoots: [String]
    var failures: [String]
}

/// 探して、記録と突き合わせ、Time Machine の除外を付けるまで。メインスレッドの外で動かす
enum ScanPipeline {
    static func run(
        settings: AppSettings, records: [ExclusionRecord], ignored: [IgnoredFolder],
        homeDirectory: String, backup: any BackupExclusionManaging
    ) -> ScanOutcome {
        let scanner = FolderScanner(
            targetNames: Set(settings.folderNames),
            skippedPaths: [homeDirectory + "/Library", homeDirectory + "/.Trash"]
        )
        let result = scanner.scan(roots: settings.searchRoots)
        var failures: [String] = []
        let plan = ScanReconciler.reconcile(
            found: result.found,
            records: records,
            ignored: ignored,
            now: Date(),
            exists: { FileManager.default.fileExists(atPath: $0) },
            isExcludedFromBackup: { path in
                do {
                    return try backup.readExclusion(path)
                } catch {
                    failures.append("\(path): \(error.localizedDescription)")
                    return nil
                }
            }
        )

        var failedPaths: Set<String> = []
        for path in plan.pathsToExclude {
            do {
                try backup.setExcluded(path, true)
            } catch {
                failures.append("\(path): \(error.localizedDescription)")
                failedPaths.insert(path)
            }
        }

        return ScanOutcome(
            records: plan.recordsAfterApplying(failed: failedPaths, previous: records),
            ignored: plan.ignored,
            newCount: plan.pathsToExclude.count - failedPaths.count,
            unreadableRoots: result.unreadableRoots,
            failures: failures
        )
    }
}

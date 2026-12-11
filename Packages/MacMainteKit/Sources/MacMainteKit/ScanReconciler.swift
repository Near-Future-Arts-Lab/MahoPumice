import Foundation

/// 探索結果と今までの記録を突き合わせた結果
public struct ReconcilePlan: Equatable, Sendable {
    /// 新しい記録の一覧
    public var records: [ExclusionRecord]
    /// 今回 Time Machine から除外する必要があるパス
    public var pathsToExclude: [String]
    /// 整理後の「自動で除外しない」一覧
    public var ignored: [IgnoredFolder]

    public init(records: [ExclusionRecord], pathsToExclude: [String], ignored: [IgnoredFolder]) {
        self.records = records
        self.pathsToExclude = pathsToExclude
        self.ignored = ignored
    }
}

public enum ScanReconciler {
    public static func reconcile(
        found: [FoundFolder],
        records: [ExclusionRecord],
        ignored: [IgnoredFolder],
        now: Date,
        exists: (String) -> Bool,
        isExcludedFromBackup: (String) -> Bool
    ) -> ReconcilePlan {
        let keptIgnored = ignored.filter { exists($0.path) }
        let ignoredPaths = Set(keptIgnored.map(\.path))

        var recordsByPath: [String: ExclusionRecord] = [:]
        for record in records where exists(record.path) {
            recordsByPath[record.path] = record
        }

        var pathsToExclude: [String] = []
        let foundPaths = Set(found.map(\.path))

        for folder in found where !ignoredPaths.contains(folder.path) {
            if let record = recordsByPath[folder.path] {
                // node_modules を作り直すと Time Machine の印が消えるので付け直す
                if !isExcludedFromBackup(folder.path) {
                    recordsByPath[folder.path] = ExclusionRecord(
                        path: folder.path,
                        kind: record.kind == .manual ? .manual : .auto,
                        excludedAt: now
                    )
                    pathsToExclude.append(folder.path)
                }
            } else if isExcludedFromBackup(folder.path) {
                recordsByPath[folder.path] = ExclusionRecord(path: folder.path, kind: .existing, excludedAt: now)
            } else {
                recordsByPath[folder.path] = ExclusionRecord(path: folder.path, kind: .auto, excludedAt: now)
                pathsToExclude.append(folder.path)
            }
        }

        // 手動で追加したものは名前のルールで見つからないので、印が消えていないかここで確かめる
        for record in recordsByPath.values
        where record.kind == .manual && !foundPaths.contains(record.path) && !isExcludedFromBackup(record.path) {
            recordsByPath[record.path] = ExclusionRecord(path: record.path, kind: .manual, excludedAt: now)
            pathsToExclude.append(record.path)
        }

        return ReconcilePlan(
            records: recordsByPath.values.sorted { $0.path < $1.path },
            pathsToExclude: pathsToExclude.sorted(),
            ignored: keptIgnored
        )
    }
}

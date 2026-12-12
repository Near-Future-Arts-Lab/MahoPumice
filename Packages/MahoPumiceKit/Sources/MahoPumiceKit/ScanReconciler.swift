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

    /// 新規の失敗は記録せず、再設定に失敗した手動追加は元の日時のまま次回も試す。
    public func recordsAfterApplying(failed: Set<String>, previous: [ExclusionRecord]) -> [ExclusionRecord] {
        guard !failed.isEmpty else { return records }
        var manual: [String: ExclusionRecord] = [:]
        for record in previous where record.kind == .manual {
            manual[record.path] = record
        }
        return records.compactMap { failed.contains($0.path) ? manual[$0.path] : $0 }
    }
}

public enum ScanReconciler {
    public static func reconcile(
        found: [FoundFolder],
        records: [ExclusionRecord],
        ignored: [IgnoredFolder],
        now: Date,
        exists: (String) -> Bool,
        isExcludedFromBackup: (String) -> Bool?
    ) -> ReconcilePlan {
        let keptIgnored = ignored.filter { exists($0.path) }
        let ignoredPaths = Set(keptIgnored.map(\.path))

        var recordsByPath: [String: ExclusionRecord] = [:]
        for record in records where exists(record.path) {
            recordsByPath[record.path] = record
        }

        var pathsToExclude: [String] = []
        let foundPaths = Set(found.map(\.path))

        // 親と子の両方が探索場所に登録されていても、同じパスは一度だけ処理する。
        for path in foundPaths.subtracting(ignoredPaths) {
            // 読み取り失敗を「印なし」と誤認して、既存の除外を引き取らない。
            guard let excluded = isExcludedFromBackup(path) else { continue }
            if let record = recordsByPath[path] {
                // node_modules を作り直すと Time Machine の印が消えるので付け直す
                if !excluded {
                    recordsByPath[path] = ExclusionRecord(
                        path: path,
                        kind: record.kind == .manual ? .manual : .auto,
                        excludedAt: now
                    )
                    pathsToExclude.append(path)
                }
            } else if excluded {
                recordsByPath[path] = ExclusionRecord(path: path, kind: .existing, excludedAt: now)
            } else {
                recordsByPath[path] = ExclusionRecord(path: path, kind: .auto, excludedAt: now)
                pathsToExclude.append(path)
            }
        }

        // 手動で追加したものは名前のルールで見つからないので、印が消えていないかここで確かめる
        for record in recordsByPath.values
        where record.kind == .manual && !foundPaths.contains(record.path) && isExcludedFromBackup(record.path) == false {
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

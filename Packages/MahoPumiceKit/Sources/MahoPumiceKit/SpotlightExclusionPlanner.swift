import Foundation

/// Spotlight の除外リスト（VolumeConfiguration.plist の Exclusions）をどう書き換えるか
public struct SpotlightExclusionPlan: Equatable, Sendable {
    /// 書き換え後の Exclusions
    public var exclusions: [String]
    /// 書き換え後にアプリが管理しているパス
    public var managed: Set<String>
    public var added: [String]
    public var removed: [String]

    /// 全利用者の同期対象と旧形式の管理対象がなくなった場合だけ登録を外せる。
    public var canUnregisterHelper = false

    public var changed: Bool { !added.isEmpty || !removed.isEmpty }

    public init(exclusions: [String], managed: Set<String>, added: [String], removed: [String]) {
        self.exclusions = exclusions
        self.managed = managed
        self.added = added
        self.removed = removed
    }
}

public enum SpotlightExclusionPlanner {
    /// 除外リストのうち、アプリが足したもの（previouslyManaged）だけを desired にそろえる。
    /// 利用者がシステム設定から入れたものには触らない
    public static func plan(current: [String], previouslyManaged: Set<String>, desired: Set<String>) -> SpotlightExclusionPlan {
        let pathsToRemove = previouslyManaged.subtracting(desired)
        var exclusions = current.filter { !pathsToRemove.contains($0) }
        let removed = Set(current).intersection(pathsToRemove).sorted()

        // すでに入っているものは、アプリが足したものなら管理を続け、利用者のものなら引き取らない
        var managed = previouslyManaged.intersection(desired).intersection(exclusions)
        let existing = Set(exclusions)
        var added: [String] = []
        for path in desired.sorted() where !existing.contains(path) {
            exclusions.append(path)
            added.append(path)
            managed.insert(path)
        }

        return SpotlightExclusionPlan(exclusions: exclusions, managed: managed, added: added, removed: removed)
    }
}

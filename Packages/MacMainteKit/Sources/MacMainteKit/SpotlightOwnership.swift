import Foundation

/// managed はアプリが実際に追加したもの。利用者の除外と重なる要望もユーザー別に覚えておく。
struct SpotlightOwnership: Codable, Equatable {
    var managed: Set<String> = []
    var requests: [String: Set<String>] = [:]

    var requestedPaths: Set<String> {
        requests.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    mutating func reconcile(
        current: [String], userID: UInt32, desired: Set<String>, releasingLegacyPaths: Set<String>
    ) -> SpotlightExclusionPlan {
        // 旧形式は管理対象の配列だけ。所有者がわからない項目は、その利用者が同期・解除するまで残す。
        let unassigned = managed.subtracting(requestedPaths).subtracting(releasingLegacyPaths)
        requests[String(userID)] = desired.isEmpty ? nil : desired
        var plan = SpotlightExclusionPlanner.plan(
            current: current,
            previouslyManaged: managed,
            desired: requestedPaths.union(unassigned.intersection(current))
        )
        managed = plan.managed
        plan.canUnregisterHelper = requests.isEmpty && managed.isEmpty
        return plan
    }
}

/// plist と管理記録の両方を更新するときは、変更の前後を先に1ファイルに記録する。
/// 途中で終了しても、次の読み込み時に plist に反映された側を選べる。
struct SpotlightLedger: Codable {
    var committed: SpotlightOwnership
    var pending: Pending?

    struct Pending: Codable {
        var next: SpotlightOwnership
        var added: Set<String>
        var removed: Set<String>

        func wasApplied(to paths: Set<String>) throws -> Bool {
            if added.isSubset(of: paths), removed.isDisjoint(with: paths) { return true }
            if removed.isSubset(of: paths), added.isDisjoint(with: paths) { return false }
            // ほかのソフトによる変更などで判別できなければ、管理記録を上書きしない。
            throw SpotlightConfigurationError.recoveryConflict
        }
    }

    static func load(from url: URL, current: [String]) throws -> SpotlightOwnership {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return SpotlightOwnership()
        }
        let decoder = JSONDecoder()
        if let legacy = try? decoder.decode([String].self, from: data) {
            return SpotlightOwnership(managed: Set(legacy))
        }
        guard let ledger = try? decoder.decode(Self.self, from: data) else {
            throw SpotlightConfigurationError.invalidManagedList
        }
        guard let pending = ledger.pending else { return ledger.committed }
        let recovered = try pending.wasApplied(to: Set(current)) ? pending.next : ledger.committed
        try Self(committed: recovered).save(to: url)
        return recovered
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

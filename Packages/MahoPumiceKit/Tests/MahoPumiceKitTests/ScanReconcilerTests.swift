import Foundation
import Testing
@testable import MahoPumiceKit

@Suite("ScanReconciler")
struct ScanReconcilerTests {
    let earlier = Date(timeIntervalSince1970: 1_000)
    let now = Date(timeIntervalSince1970: 2_000)

    func reconcile(
        found: [String],
        records: [ExclusionRecord] = [],
        ignored: [IgnoredFolder] = [],
        missing: Set<String> = [],
        alreadyExcluded: Set<String> = []
    ) -> ReconcilePlan {
        ScanReconciler.reconcile(
            found: found.map(FoundFolder.init(path:)),
            records: records,
            ignored: ignored,
            now: now,
            exists: { !missing.contains($0) },
            isExcludedFromBackup: { alreadyExcluded.contains($0) }
        )
    }

    @Test("まだ除外されていないフォルダは自動として記録し、除外対象にする")
    func newFolderIsExcluded() {
        let plan = reconcile(found: ["/p/a/node_modules"])

        #expect(plan.records == [ExclusionRecord(path: "/p/a/node_modules", kind: .auto, excludedAt: now)])
        #expect(plan.pathsToExclude == ["/p/a/node_modules"])
    }

    @Test("すでに除外済みのフォルダは既存として記録し、除外し直さない")
    func alreadyExcludedFolderIsRecordedAsExisting() {
        let plan = reconcile(found: ["/p/a/node_modules"], alreadyExcluded: ["/p/a/node_modules"])

        #expect(plan.records == [ExclusionRecord(path: "/p/a/node_modules", kind: .existing, excludedAt: now)])
        #expect(plan.pathsToExclude.isEmpty)
    }

    @Test("自動で除外しないフォルダは記録も除外もしない")
    func ignoredFolderIsSkipped() {
        let ignored = [IgnoredFolder(path: "/p/a/node_modules", ignoredAt: earlier)]
        let plan = reconcile(found: ["/p/a/node_modules"], ignored: ignored)

        #expect(plan.records.isEmpty)
        #expect(plan.pathsToExclude.isEmpty)
        #expect(plan.ignored == ignored)
    }

    @Test("なくなったフォルダは記録からも「除外しない」一覧からも消す")
    func missingFoldersAreDropped() {
        let records = [
            ExclusionRecord(path: "/p/gone/node_modules", kind: .auto, excludedAt: earlier),
            ExclusionRecord(path: "/p/manual", kind: .manual, excludedAt: earlier),
        ]
        let ignored = [IgnoredFolder(path: "/p/gone2/node_modules", ignoredAt: earlier)]
        let plan = reconcile(
            found: [],
            records: records,
            ignored: ignored,
            missing: ["/p/gone/node_modules", "/p/gone2/node_modules"],
            alreadyExcluded: ["/p/manual"]
        )

        #expect(plan.records == [records[1]])
        #expect(plan.ignored.isEmpty)
    }

    @Test("作り直されて除外の印が消えたフォルダは除外し直し、日時を更新して自動にする")
    func recreatedFolderIsExcludedAgain() {
        let records = [ExclusionRecord(path: "/p/a/node_modules", kind: .existing, excludedAt: earlier)]
        let plan = reconcile(found: ["/p/a/node_modules"], records: records)

        #expect(plan.records == [ExclusionRecord(path: "/p/a/node_modules", kind: .auto, excludedAt: now)])
        #expect(plan.pathsToExclude == ["/p/a/node_modules"])
    }

    @Test("手動で追加したフォルダの印が消えていたら、探索で見つからなくても除外し直す")
    func manualFolderIsExcludedAgain() {
        let records = [ExclusionRecord(path: "/p/manual", kind: .manual, excludedAt: earlier)]
        let plan = reconcile(found: [], records: records)

        #expect(plan.records == [ExclusionRecord(path: "/p/manual", kind: .manual, excludedAt: now)])
        #expect(plan.pathsToExclude == ["/p/manual"])
    }

    @Test("印が残っている記録はそのままにし、探索で見つからなかった記録も残す")
    func untouchedRecordsAreKept() {
        let records = [
            ExclusionRecord(path: "/p/a/node_modules", kind: .auto, excludedAt: earlier),
            ExclusionRecord(path: "/p/manual", kind: .manual, excludedAt: earlier),
        ]
        let plan = reconcile(
            found: ["/p/a/node_modules"],
            records: records,
            alreadyExcluded: ["/p/a/node_modules", "/p/manual"]
        )

        #expect(plan.records == records)
        #expect(plan.pathsToExclude.isEmpty)
    }
}

extension ScanReconcilerTests {
    @Test("探索場所が重複しても、除外するパスと新規の記録は1件だけ")
    func overlappingRoots() {
        let path = "/p/project/node_modules"
        let plan = reconcile(found: [path, path])
        #expect(plan.pathsToExclude == [path])
        #expect(plan.records.map(\.path) == [path])
    }

    @Test("再設定に失敗した手動追加は次回も試し、失敗した新規追加は記録しない")
    func retryManualFolder() {
        let manual = ExclusionRecord(path: "/manual", kind: .manual, excludedAt: earlier)
        let plan = reconcile(found: ["/p/node_modules", "/ok/node_modules"], records: [manual])
        let saved = plan.recordsAfterApplying(failed: ["/manual", "/p/node_modules"], previous: [manual])
        #expect(saved == [manual, ExclusionRecord(path: "/ok/node_modules", kind: .auto, excludedAt: now)])
        #expect(reconcile(found: [], records: saved).pathsToExclude == ["/manual"])
    }
}

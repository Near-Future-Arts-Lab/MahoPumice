import Testing
@testable import MahoPumiceKit

@Suite("SpotlightExclusionPlanner")
struct SpotlightExclusionPlannerTests {
    @Test("まだない管理対象を追加し、管理対象として覚える")
    func addsDesiredPaths() {
        let plan = SpotlightExclusionPlanner.plan(
            current: ["/user/own"],
            previouslyManaged: [],
            desired: ["/p/b/node_modules", "/p/a/node_modules"]
        )

        #expect(plan.exclusions == ["/user/own", "/p/a/node_modules", "/p/b/node_modules"])
        #expect(plan.managed == ["/p/a/node_modules", "/p/b/node_modules"])
        #expect(plan.added == ["/p/a/node_modules", "/p/b/node_modules"])
        #expect(plan.removed.isEmpty)
        #expect(plan.changed)
    }

    @Test("いらなくなった管理対象だけを外し、利用者が入れたものは残す")
    func removesOnlyManagedPaths() {
        let plan = SpotlightExclusionPlanner.plan(
            current: ["/user/own", "/p/a/node_modules", "/p/b/node_modules"],
            previouslyManaged: ["/p/a/node_modules", "/p/b/node_modules"],
            desired: ["/p/b/node_modules"]
        )

        #expect(plan.exclusions == ["/user/own", "/p/b/node_modules"])
        #expect(plan.managed == ["/p/b/node_modules"])
        #expect(plan.removed == ["/p/a/node_modules"])
        #expect(plan.added.isEmpty)
    }

    @Test("利用者がすでに入れているパスは重ねて入れず、管理対象にもしない")
    func doesNotTakeOverUserEntries() {
        let plan = SpotlightExclusionPlanner.plan(
            current: ["/p/a/node_modules"],
            previouslyManaged: [],
            desired: ["/p/a/node_modules"]
        )

        #expect(plan.exclusions == ["/p/a/node_modules"])
        #expect(plan.managed.isEmpty)
        #expect(!plan.changed)
    }

    @Test("管理対象が設定画面から消されていたら入れ直す")
    func restoresManagedPathRemovedElsewhere() {
        let plan = SpotlightExclusionPlanner.plan(
            current: [],
            previouslyManaged: ["/p/a/node_modules"],
            desired: ["/p/a/node_modules"]
        )

        #expect(plan.exclusions == ["/p/a/node_modules"])
        #expect(plan.managed == ["/p/a/node_modules"])
        #expect(plan.added == ["/p/a/node_modules"])
    }

    @Test("変わらなければ changed は false")
    func noChange() {
        let plan = SpotlightExclusionPlanner.plan(
            current: ["/user/own", "/p/a/node_modules"],
            previouslyManaged: ["/p/a/node_modules"],
            desired: ["/p/a/node_modules"]
        )

        #expect(plan.exclusions == ["/user/own", "/p/a/node_modules"])
        #expect(!plan.changed)
    }
}

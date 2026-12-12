import Foundation
import ServiceManagement
import Testing

@Suite("常駐アプリの登録確認")
struct ResidentInventoryTests {
    @Test("起動条件と許可状態を別々に扱い、登録から動作中とは推定しない")
    func launchJobs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs: [[String: Any]] = [
            ["Label": "startup", "RunAtLoad": true, "ProgramArguments": ["tool", "private-value"]],
            ["Label": "always", "KeepAlive": true],
            ["Label": "retry", "KeepAlive": ["SuccessfulExit": false]],
            ["Label": "conditional", "KeepAlive": ["AfterInitialDemand": true]],
            ["Label": "on-demand"],
            ["Program": "/missing-label"],
        ]
        for (index, job) in jobs.enumerated() {
            let data = try PropertyListSerialization.data(fromPropertyList: job, format: .binary, options: 0)
            try data.write(to: directory.appendingPathComponent("\(index).plist"))
        }
        try Data("broken".utf8).write(to: directory.appendingPathComponent("broken.plist"))

        var agents = ResidentInventory()
        agents.read(directory, source: "Agent") { $0.lastPathComponent == "0.plist" ? .requiresApproval : .enabled }
        #expect(agents.items.map(\.name) == ["startup", "always", "retry", "conditional", "on-demand"])
        #expect(agents.items.map(\.kind) == [.login, .login, .login, .background, .background])
        #expect(agents.items.first?.status == "要許可")
        #expect(!agents.items.contains { $0.detail.contains("private-value") })
        #expect(agents.unreadable == 2)

        var daemons = ResidentInventory()
        daemons.read(directory, source: "Daemon", daemon: true) { _ in .notFound }
        #expect(daemons.items.count == 5)
        #expect(daemons.items.allSatisfy { $0.kind == .background && $0.status == "登録状態不明" })
    }
}

import Foundation
import Testing

@Suite("メモリ診断")
struct MemoryTests {
    private static let mib: Int64 = 1 << 20

    private static func snapshot(_ date: Date, _ mib: Int64, _ pressure: MemoryPressure = .normal) -> MemorySnapshot {
        let group = MemoryGroup(name: "App", bytes: mib * Self.mib, processes: [])
        return MemorySnapshot(date: date, pressure: pressure, total: 64 << 30,
                              used: 28 << 30, compressed: nil, swap: 0, groups: [group])
    }

    @Test("top のフットプリントと ps の実行パスを突き合わせ、補助アプリ・CLI・MCP を一度ずつ集計")
    func grouping() throws {
        let table = """
        PhysMem: 47G used
        PID PPID MEM COMMAND
         41  1  1.5G ChatGPT
         42  41 512M+ Codex (Renderer)
         43  42 128M codex
         44  43 2048K node
         45  44 1M node
         46  1  0B WindowServer
         47  1  ??? unknown
         48  1  64M sysinfod
         49  1  128M Google Chrome
         50  99  15M orphan
        """
        let names = """
          41 /Applications/ChatGPT.app/Contents/MacOS/ChatGPT
          42 /Applications/ChatGPT.app/Contents/Frameworks/Codex Helper.app/Contents/MacOS/Codex Helper
          43 /opt/homebrew/bin/codex
          44 npm exec @example/some-mcp --private-option
          45 /opt/homebrew/bin/node
          48 /Applications/ESET Endpoint Security.app/Contents/MacOS/sysinfod
          49 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
        """
        let processes = MemorySampler.parse(table: table, names: names)
        let groups = MemoryGroup.aggregate(processes)
        #expect(groups.map(\.name) == ["ChatGPT", "Google Chrome", "ESET Endpoint Security", "orphan", "WindowServer"])
        let first = try #require(groups.first)
        #expect(first.isAI)
        #expect(first.bytes == 2_179 * Self.mib)
        #expect(first.processes.map(\.name) == ["ChatGPT", "Codex Helper", "codex", "npm (MCP)", "node"])
        #expect(groups.flatMap(\.processes).count == 9)
        #expect(groups.last?.bytes == 0)
    }

    @Test("ターミナル経由の AI ツールと循環した PID を扱う")
    func parentChain() {
        let processes = [
            MemoryProcess(id: 2, parent: 1, command: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", bytes: 5),
            MemoryProcess(id: 3, parent: 2, command: "/usr/bin/zsh", bytes: 4),
            MemoryProcess(id: 4, parent: 3, command: "/usr/local/bin/claude", bytes: 10),
            MemoryProcess(id: 5, parent: 4, command: "/usr/local/bin/node", bytes: 10),
            MemoryProcess(id: 6, parent: 7, command: "a", bytes: 8),
            MemoryProcess(id: 7, parent: 6, command: "b", bytes: 8),
        ]
        let groups = MemoryGroup.aggregate(processes + [processes[0]])
        #expect(groups.filter(\.isAI).map(\.name) == ["claude"])
        #expect(groups.first?.bytes == 20)
        #expect(groups.reduce(0) { $0 + $1.bytes } == 45)
    }

    @Test("Orca・T3 Code・Sakana Code を AI ツールとして判定")
    func additionalAITools() {
        let processes = [
            MemoryProcess(id: 20, parent: 1, command: "/Applications/Orca.app/Contents/MacOS/Orca", bytes: 10),
            MemoryProcess(id: 21, parent: 1, command: "/Applications/T3 Code.app/Contents/MacOS/T3 Code", bytes: 10),
            MemoryProcess(id: 22, parent: 1, command: "/Applications/Sakana Code.app/Contents/MacOS/Sakana Code", bytes: 10),
        ]
        let groups = MemoryGroup.aggregate(processes)
        #expect(groups.filter(\.isAI).map(\.name).sorted() == ["Orca", "Sakana Code", "T3 Code"])
    }

    @Test("同じアプリの複数の CLI に子プロセスを割り当て、入れ子の分を二重計上しない")
    func commandGroups() throws {
        let processes = [
            MemoryProcess(id: 10, parent: 1, command: "/Applications/Claude.app/Contents/MacOS/Claude", bytes: 100),
            MemoryProcess(id: 11, parent: 10, command: "claude", bytes: 80),
            MemoryProcess(id: 12, parent: 11, command: "npm exec example-mcp", bytes: 10),
            MemoryProcess(id: 13, parent: 12, command: "node", bytes: 5),
            MemoryProcess(id: 14, parent: 11, command: "codex", bytes: 20),
            MemoryProcess(id: 15, parent: 14, command: "node", bytes: 5),
            MemoryProcess(id: 16, parent: 10, command: "claude", bytes: 50),
        ]
        let group = try #require(MemoryGroup.aggregate(processes).first)
        #expect(group.commandGroups.map(\.bytes) == [95, 50, 25])
        #expect(group.commandGroups.first?.processes.map(\.id) == [11, 12, 13])
        #expect(group.commandGroups.flatMap(\.processes).count == 6)
    }

    @Test("一時的なピークと欠測を除き、30分にわたる1GB以上の上昇を検出")
    func growth() throws {
        let start = Date()
        func series(_ values: [Int64], gap: Int = 0) -> MemoryHistory {
            var history = MemoryHistory()
            for (index, value) in values.enumerated() {
                let seconds = index * 300 + (index > 3 ? gap : 0)
                _ = history.append(Self.snapshot(start.addingTimeInterval(Double(seconds)), value))
            }
            return history
        }
        let rising: [Int64] = [100, 310, 510, 700, 910, 910, 1150]
        let growth = try #require(series(rising).growth.first)
        #expect(growth.since == start)
        #expect(growth.increase == 1050 * Self.mib)
        #expect(series(rising, gap: 3_600).growth.isEmpty)
        #expect(series(rising + Array(repeating: 1150, count: 7)).growth.isEmpty)
        #expect(series([100, 1400, 1400, 1400, 1400, 1400, 1400]).growth.isEmpty)
        #expect(series([100, 300, 600, 1200, 300, 810, 1200]).growth.isEmpty)
        #expect(series([100, 300, 500, 600, 700, 800, 900]).growth.isEmpty)
    }

    @Test("圧迫への遷移と回復を残し、同一状態での再計測は間引く")
    func incidents() {
        var history = MemoryHistory()
        let start = Date()
        for (i, level) in [MemoryPressure.normal, .normal, .warning, .warning, .critical, .normal, .warning].enumerated() {
            _ = history.append(Self.snapshot(start.addingTimeInterval(Double(i)), Int64(i), level))
        }
        #expect(history.points.map(\.pressure) == [.normal, .warning, .critical, .normal, .warning])
        #expect(history.points.filter(\.incident).map(\.pressure) == [.warning, .critical, .warning])
        #expect(history.points.filter(\.incident).first?.apps["App"] == 2 * Self.mib)
        #expect(history.points.first?.compressed == nil)
    }

    @Test("7日間の履歴を日付をまたいで復元し、破損した日と無関係なファイルを区別する")
    func retention() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryHistoryStore(homeDirectory: root.path)
        let now = Date(timeIntervalSince1970: 20_000 * 86_400 + 2_000)
        var history = MemoryHistory()
        for days in [9, 7, 2, 1, 0] {
            _ = history.append(Self.snapshot(now.addingTimeInterval(Double(-days * 86_400)), 123, .warning))
            try await store.save(history)
        }
        let dir = root.appendingPathComponent("Library/Caches/Maho Pumice/Memory")
        try Data("broken".utf8).write(to: dir.appendingPathComponent("19998.json"))
        let other = dir.appendingPathComponent("other.json")
        try Data().write(to: other)
        let restored = try await store.load(now: now)
        #expect(restored.points.count == 3)
        #expect(restored.points.first?.date == now.addingTimeInterval(-7 * 86_400))
        #expect(restored.points.last?.apps["App"] == 123 * Self.mib)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("19991.json").path))
        try await store.clear()
        #expect(try await store.load(now: now).points.isEmpty)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("自動記録を復元し、計測失敗時は前回の表示を維持する。消去で復活しない")
    @MainActor
    func monitor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryHistoryStore(homeDirectory: root.path)
        let monitor = MemoryMonitor(store: store) { event in
            guard let event else { throw MemorySampler.Failure.empty }
            return Self.snapshot(Date(), 123, event)
        }
        await monitor.refresh(event: .warning)
        await monitor.refresh(event: .normal)
        await monitor.refresh()
        #expect(monitor.error != nil)
        #expect(monitor.latest?.pressure == .normal)
        #expect(monitor.history.points.count == 2)
        let reloaded = MemoryMonitor(store: store) { _ in Self.snapshot(Date(), 456) }
        await reloaded.refresh()
        #expect(reloaded.history.points.filter(\.incident).count == 1)
        await reloaded.clear()
        #expect(reloaded.history.points.isEmpty)
        #expect(reloaded.latest?.groups.first?.bytes == 456 * Self.mib)
        #expect(try await store.load().points.isEmpty)
    }

    @Test("AI CLI だけに終了を要求し、計測後に起動し直したものや重複は対象外にする")
    func terminateCommands() {
        func command(_ id: Int32, _ name: String, start: UInt64?) -> MemoryProcess {
            var process = MemoryProcess(id: id, parent: 1, command: name, bytes: 1)
            process.start = start
            return process
        }
        let target = command(20, "cursor-agent", start: 100)
        let restarted = command(21, "claude", start: 100)
        let unknown = command(22, "codex", start: nil)
        let helper = command(23, "node", start: 100)
        var sent: [Int32] = []
        let results = CommandTerminator.terminate([target, target, restarted, unknown, helper],
                                                  currentStart: { $0 == 21 ? 200 : 100 },
                                                  send: { sent.append($0); return 0 })
        #expect(sent == [20])
        #expect(results.count == 4)
        #expect(results.first?.contains("終了を要求しました") == true)
        #expect(results.dropFirst().allSatisfy { !$0.contains("終了を要求しました") })
    }

    @Test("実際に起動した CLI へ SIGTERM を送って終了させる")
    func terminateRunningProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        var process = MemoryProcess(id: child.processIdentifier, parent: 1, command: "claude", bytes: 1)
        process.start = DevelopmentService.processStart(child.processIdentifier)
        #expect(process.start != nil)
        let results = CommandTerminator.terminate([process])
        #expect(results.first?.contains("終了を要求しました") == true)
        for _ in 0..<20 where child.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!child.isRunning)
        #expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGTERM)
    }
}

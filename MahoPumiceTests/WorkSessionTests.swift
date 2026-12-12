import Foundation
import Testing

@MainActor
@Suite("作業終了プリセット")
struct WorkSessionTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { StateStore(homeDirectory: root.path).workPresets }

    private func app(pid: Int32 = 81, launched: TimeInterval = 100, path: String = "/private/work/Example.app") -> WorkApp {
        WorkApp(pid: pid, launched: Date(timeIntervalSince1970: launched), name: "Example",
                bundle: "com.example.test", url: URL(fileURLWithPath: path))
    }

    @Test("プリセットはパスを記録せず、再起動した同一アプリを照合し、曖昧な対象と別パスを除く")
    func persistAndMatch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = app()
        let session = WorkSession(file: file, runningApps: { [first] })
        session.load()
        #expect(session.save(name: "開発", targets: [.app(first)]))
        #expect(!session.save(name: "開発", targets: [.app(first)]))
        let data = try String(contentsOf: file, encoding: .utf8)
        #expect(!data.contains("private") && !data.contains("Example"))
        let restarted = app(pid: 92, launched: 120)
        let next = WorkSession(file: file, runningApps: { [first, restarted] })
        next.load()
        let preset = try #require(next.presets.first)
        #expect(!next.save(name: "複数起動", targets: [.app(first)]))
        #expect(preset.selection(in: next.targets).isEmpty)
        #expect(preset.selection(in: [.app(app(path: "/other/Example.app"))]).isEmpty)
        #expect(preset.selection(in: [.app(restarted)]) == [WorkTarget.app(restarted).id])
        next.delete(preset)
        session.load()
        #expect(session.presets.isEmpty)
    }

    @Test("壊れたプリセットは空の一覧で上書きしない")
    func invalid() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: file)
        let first = app()
        let session = WorkSession(file: file, runningApps: { [first] })
        session.load()
        #expect(!session.canSave && session.message != nil)
        #expect(!session.save(name: "開発", targets: [.app(first)]))
        #expect(try String(contentsOf: file, encoding: .utf8) == "invalid")
    }

    @Test("確認した1件だけに対して実行し、終了要求が失敗した場合も前後を独立に計測する")
    func confirmed() async throws {
        let first = app()
        let other = app(pid: 92, path: "/other/Example.app")
        let session = WorkSession(file: file, runningApps: { [first, other] })
        session.load()
        var events: [String] = []
        func measure() async -> HealthSnapshot {
            events.append("measure")
            return HealthSnapshot(date: Date(), interval: 1, cpuPercent: events.count == 1 ? 80 : 50, io: nil,
                                  usedMemory: nil, pressure: .normal, space: nil, thermal: .nominal)
        }
        func quit(_ target: WorkApp) -> String {
            events.append(target.id)
            return "終了できません"
        }
        await session.runConfirmed([], measure: measure, quit: quit)
        #expect(events.isEmpty)
        await session.runConfirmed([.app(first)], measure: measure, quit: quit)
        #expect(events == ["measure", first.id, "measure"])
        let result = try #require(session.result)
        #expect(result.before.cpuPercent == 80)
        #expect(result.after.cpuPercent == 50)
        #expect(result.messages == ["Example　終了できません"])
        await session.remeasure(after: measure)
        #expect(events == ["measure", first.id, "measure", "measure"])
        #expect(session.result?.before.cpuPercent == 80)
        #expect(!session.running)
    }
}

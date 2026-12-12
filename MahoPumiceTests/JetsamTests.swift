import Foundation
import Testing

@Suite("macOS 診断ログ")
struct JetsamTests {
    private static let file = URL(fileURLWithPath: "/JetsamEvent-example.ips")
    private static let report = """
    {"timestamp":"2026-12-10 00:00:00.00 +0900","bug_type":"298"}
    {
        "date":"2026-12-12 09:00:00.12 +0900",
        "memoryStatus":{"pageSize":16384},
        "largestProcess":"Other",
        "processes":[
            {"name":"Other","rpages":80,"coalition":1},
            {"name":"Helper","rpages":31,"coalition":2},
            {"name":"Editor","rpages":60,"coalition":2},
            {"name":"Daemon","rpages":5,"coalition":3,"reason":"per-process-limit"}
        ]
    }
    """

    @Test("本文の時刻を優先し、最大グループと個別上限で終了した対象を区別する")
    func groups() throws {
        let report = try JetsamReport(data: Data(Self.report.utf8), file: Self.file)
        let date = try #require(report.date)
        let midnight = try Date("2026-12-12T00:00:00Z", strategy: .iso8601)
        #expect(abs(date.timeIntervalSince(midnight) - 0.12) < 0.001)
        #expect(report.groups.map(\.name) == ["Editor", "Other", "Daemon"])
        #expect(report.groups.first?.count == 2)
        let bytes = try #require(report.groups.first?.bytes)
        let expectedBytes: Int64 = 91 * 16_384
        #expect(bytes == expectedBytes)
        #expect(report.terminations.map(\.name) == ["Daemon"])
        #expect(report.terminations.first?.cause == .limit)
    }

    @Test("全体の逼迫と未知の理由を混同せず、不明な使用量はゼロや推測値に置き換えない")
    func reasons() throws {
        let body = """
        {"processes":[
            {"name":"One","rpages":6,"coalition":0,"reason":"vm-pageshortage"},
            {"name":"Two","rpages":0,"coalition":0,"reason":"future-reason"},
            {"name":"Three","reason":"highwater"}
        ]}
        """
        let report = try JetsamReport(data: Data(body.utf8), file: Self.file)
        #expect(report.terminations.map(\.cause) == [.pressure, .unknown, .limit])
        #expect(report.terminations[1].reason == "future-reason")
        #expect(report.groups.map(\.pages) == [6, 0])
        #expect(report.groups.first?.bytes == nil)
        #expect(report.date == nil)
        #expect(report.missingUsage == 1)
    }

    @Test("Retired を含めて読み、破損・無関係・リンクを除外して、存在しないフォルダを許容する")
    func scan() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let retired = root.appendingPathComponent("Retired")
        try manager.createDirectory(at: retired, withIntermediateDirectories: true)
        let valid = retired.appendingPathComponent("JetsamEvent-A.ips")
        try Data(Self.report.utf8).write(to: valid)
        try Data("broken".utf8).write(to: root.appendingPathComponent("JetsamEvent-B.ips"))
        try Data(Self.report.utf8).write(to: root.appendingPathComponent("other.ips"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("JetsamEvent-C.ips"), withDestinationURL: valid)
        let reader = JetsamLogReader(roots: [root, root.appendingPathComponent("absent")])
        let result = await reader.read()
        #expect(result.reports.map(\.id.lastPathComponent) == [valid.lastPathComponent])
        #expect(result.invalid == 1)
        #expect(result.unreadable == 1)
    }
}

import Foundation

enum MemoryPressure: Int, Codable, Sendable {
    case unknown = 0, normal = 1, warning = 2, critical = 4

    var isHigh: Bool { self == .warning || self == .critical }

    var label: String {
        switch self {
        case .unknown: "取得できません"
        case .normal: "正常"
        case .warning: "注意"
        case .critical: "危険"
        }
    }
}

struct MemoryProcess: Identifiable, Sendable {
    let id: Int32
    let parent: Int32
    let name: String
    let application: String?
    let bytes: Int64
    /// 終了前に PID の再利用を見分けるための起動時刻（µs）。AI CLI のみ計測時に記録する。
    var start: UInt64?
    var isAICommand: Bool { ["claude", "codex", "gemini", "cursor-agent"].contains(name) }

    // comm は npm などが書き換えることがある。実行名と判定できる部分だけを残す。
    init(id: Int32, parent: Int32, command: String, bytes: Int64) {
        self.id = id
        self.parent = parent
        self.bytes = bytes
        if command.hasPrefix("/") {
            let path = command as NSString
            name = path.lastPathComponent
            application = path.pathComponents.first(where: { $0.hasSuffix(".app") })
                .map { String($0.dropLast(4)) }
        } else {
            let tool = command.prefix { !$0.isWhitespace }
            if (tool == "npm" || tool == "npx") && command.lowercased().contains("mcp") {
                name = "npm (MCP)"
            } else {
                name = String(tool)
            }
            application = nil
        }
    }
}

struct MemoryGroup: Identifiable, Sendable {
    let name: String
    let bytes: Int64
    let processes: [MemoryProcess]
    /// commandGroups で作ったグループの起点となる CLI。
    var root: MemoryProcess? = nil
    var id: String { name }

    private static let aiApps: Set<String> = [
        "claude", "claude code", "chatgpt", "codex", "cursor", "gemini", "antigravity",
        "ollama", "lm studio", "windsurf", "copilot", "perplexity", "cursor-agent",
        "orca", "t3 code", "sakana code",
        // Grok Build は Cursor の名称変更後の表示名。将来 .app 名が変わった場合に備える。
        "grok build", "grok bot", "muse",
    ]
    var isAI: Bool {
        Self.aiApps.contains(name.lowercased()) || processes.contains { Self.aiApps.contains($0.name.lowercased()) }
    }

    /// 各プロセスを最も近い CLI にひも付ける。CLI を入れ子で起動しても重複させない。
    var commandGroups: [MemoryGroup] {
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.id, $0) })
        var branches: [Int32: [MemoryProcess]] = [:]
        for process in processes {
            var current: MemoryProcess? = process
            var seen: Set<Int32> = []
            while let ancestor = current, seen.insert(ancestor.id).inserted {
                if ancestor.isAICommand {
                    branches[ancestor.id, default: []].append(process)
                    break
                }
                current = byPID[ancestor.parent]
            }
        }
        return branches.compactMap { pid, items -> MemoryGroup? in
            guard let root = byPID[pid] else { return nil }
            return MemoryGroup(name: "\(root.name)  PID \(pid)", bytes: items.reduce(0) { $0 + $1.bytes },
                               processes: items, root: root)
        }.sorted { $0.bytes > $1.bytes }
    }

    /// アプリの外で動く CLI や MCP も親をたどって合算する。
    /// launchd はたどらず、親の消滅や PID 再利用による循環でも必ず停止する。
    static func aggregate(_ processes: [MemoryProcess]) -> [MemoryGroup] {
        let byPID = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var groups: [String: [MemoryProcess]] = [:]
        for item in byPID.values {
            var current = item
            var owner = item.application ?? item.name
            var seen: Set<Int32> = [item.id]
            while current.parent > 1, let parent = byPID[current.parent], seen.insert(parent.id).inserted {
                if let app = parent.application {
                    if ["Terminal", "iTerm2", "Warp", "Ghostty"].contains(app) { break }
                    owner = app
                } else if Self.aiApps.contains(parent.name.lowercased()) {
                    owner = parent.name
                }
                current = parent
            }
            groups[owner, default: []].append(item)
        }
        return groups.map { name, items in
            MemoryGroup(name: name, bytes: items.reduce(0) { $0 + $1.bytes },
                        processes: items.sorted { $0.bytes > $1.bytes })
        }.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }
}

struct MemorySnapshot: Sendable {
    let date: Date
    let pressure: MemoryPressure
    let total: Int64
    let used: Int64?
    let compressed: Int64?
    let swap: Int64?
    let groups: [MemoryGroup]
}

/// ディスクに残すのはシステムの値と上位の名前・使用量のみ。PID や実行パスは含まない。
struct MemoryPoint: Codable, Identifiable, Sendable {
    let date: Date
    let pressure: MemoryPressure
    let used: Int64?
    let compressed: Int64?
    let swap: Int64?
    let apps: [String: Int64]
    let incident: Bool
    var id: Date { date }

    init(_ snapshot: MemorySnapshot, incident: Bool) {
        date = snapshot.date
        pressure = snapshot.pressure
        used = snapshot.used
        compressed = snapshot.compressed
        swap = snapshot.swap
        apps = Dictionary(uniqueKeysWithValues: snapshot.groups.prefix(30).map { ($0.name, $0.bytes) })
        self.incident = incident
    }
}

struct MemoryGrowth: Identifiable {
    let name: String
    let since: Date
    let increase: Int64
    var id: String { name }
}

struct MemoryHistory: Sendable {
    static let retention: TimeInterval = 7 * 86_400
    static let maximumGap: TimeInterval = 12 * 60
    private(set) var points: [MemoryPoint] = []

    init(restoring saved: [MemoryPoint] = [], now: Date = Date()) {
        points = Array(saved.filter { (0...Self.retention).contains(now.timeIntervalSince($0.date)) }
            .sorted { $0.date < $1.date }.suffix(2_400))
    }

    /// 手動更新の連打では履歴を増やさず、悪化と回復は計測間隔内でも残す。
    mutating func append(_ snapshot: MemorySnapshot) -> Bool {
        let last = points.last
        let elapsed = last.map { snapshot.date.timeIntervalSince($0.date) } ?? .infinity
        if elapsed >= 0, elapsed < 240, snapshot.pressure == last?.pressure { return false }
        if elapsed < 0 { points.removeAll { $0.date > snapshot.date } }
        let incident = snapshot.pressure.isHigh &&
            (last?.pressure != snapshot.pressure || elapsed > Self.maximumGap || elapsed < 0)
        points.append(MemoryPoint(snapshot, incident: incident))
        let oldest = snapshot.date.addingTimeInterval(-Self.retention)
        if let first = points.first, first.date < oldest {
            points.removeAll { $0.date < oldest }
        }
        if points.count > 2_400 { points.removeFirst(points.count - 2_400) }
        return true
    }

    /// 最長 24 時間を遡る。欠測・スリープ・大きな減少で連続性を切り、
    /// 1 回だけ急増して横ばいのものは「増加中」にしない。
    var growth: [MemoryGrowth] {
        guard let latest = points.last else { return [] }
        let mib: Int64 = 1 << 20
        return latest.apps.compactMap { name, end -> MemoryGrowth? in
            var start = latest.date
            var value = end
            var rises = 0
            var recentRise = false
            for point in points.dropLast().reversed() {
                guard start.timeIntervalSince(point.date) <= Self.maximumGap,
                      latest.date.timeIntervalSince(point.date) <= 86_400,
                      let earlier = point.apps[name],
                      earlier <= value + 64 * mib else { break }
                if value - earlier >= 8 * mib {
                    rises += 1
                    if latest.date.timeIntervalSince(start) < 1_800 { recentRise = true }
                }
                start = point.date
                value = earlier
            }
            guard recentRise, rises >= 3, latest.date.timeIntervalSince(start) >= 1_800,
                  end - value >= 1_024 * mib else { return nil }
            return MemoryGrowth(name: name, since: start, increase: end - value)
        }.sorted { $0.increase > $1.increase }
    }
}

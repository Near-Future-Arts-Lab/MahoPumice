import Foundation

/// ps で読んだプロセス1つ分
public struct ProcessSample: Equatable, Sendable {
    public var pid: Int32
    /// 起動してから使った CPU 時間の合計（秒、ユーザーとシステムの合計）
    public var cpuSeconds: Double
    public var executablePath: String

    public var name: String { (executablePath as NSString).lastPathComponent }

    public init(pid: Int32, cpuSeconds: Double, executablePath: String) {
        self.pid = pid
        self.cpuSeconds = cpuSeconds
        self.executablePath = executablePath
    }
}

public enum ProcessListParser {
    /// `ps -axo pid=,time=,comm=` の出力を読む。形が合わない行は飛ばす
    public static func parse(_ output: String) -> [ProcessSample] {
        output.split(whereSeparator: \.isNewline).compactMap { parseLine(String($0)) }
    }

    private static func parseLine(_ line: String) -> ProcessSample? {
        // パスには空白が入ることがあるので、先頭の2つだけを区切り、残りをパスとして扱う
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count == 3,
              let pid = Int32(fields[0]),
              let cpuSeconds = parseCPUTime(String(fields[1]))
        else { return nil }
        let path = fields[2].trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        return ProcessSample(pid: pid, cpuSeconds: cpuSeconds, executablePath: path)
    }

    /// macOS の ps の TIME は、60分を超えても「分:秒.百分の一秒」で出る
    private static func parseCPUTime(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Double(parts[1]) else { return nil }
        return Double(minutes * 60) + seconds
    }
}

/// 負荷を見張る Apple の常駐プロセス（Spotlight、Apple Intelligence、写真の解析、iCloud）
public enum WatchedProcesses {
    static let exactNames: Set<String> = [
        "mds", "mds_stores", "corespotlightd", "Spotlight",
        "suggestd", "parsecd",
        "mediaanalysisd", "photoanalysisd", "photolibraryd", "cloudphotod", "VideoConversionService",
        "bird", "cloudd", "fileproviderd", "nsurlsessiond", "syncdefaultsd",
    ]
    /// 版によって名前の後ろが変わる（mdworker_shared、spotlightknowledged.importer など）ので前方一致で見る
    static let namePrefixes = ["mdworker", "spotlightknowledged", "intelligence", "knowledge"]

    public static func contains(_ name: String) -> Bool {
        exactNames.contains(name) || namePrefixes.contains { name.hasPrefix($0) }
    }
}

import Darwin
import Foundation
import MahoPumiceKit

/// 5 分ごとに 1 週間分を書き直さず、当日のファイルだけを更新する。
actor MemoryHistoryStore {
    private let directory: URL

    init(homeDirectory: String) {
        directory = ProductStorage(homeDirectory: homeDirectory).cache.appendingPathComponent("Memory")
    }

    private func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86_400) }

    private func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && Int($0.deletingPathExtension().lastPathComponent) != nil }
    }

    private func remove(_ file: URL) throws {
        if unlink(file.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func load(now: Date = Date()) throws -> MemoryHistory {
        var points: [MemoryPoint] = []
        for file in try files() {
            guard let bucket = Int(file.deletingPathExtension().lastPathComponent),
                  bucket >= day(now.addingTimeInterval(-MemoryHistory.retention)), bucket <= day(now) else {
                try remove(file)
                continue
            }
            let data = try Data(contentsOf: file)
            // 破損した 1 日分のために別の日の記録まで失わない。
            if let saved = try? JSONDecoder().decode([MemoryPoint].self, from: data) {
                points.append(contentsOf: saved)
            }
        }
        return MemoryHistory(restoring: points, now: now)
    }

    func save(_ history: MemoryHistory) throws {
        guard let last = history.points.last else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let bucket = day(last.date)
        let today = history.points.filter { day($0.date) == bucket }
        let file = directory.appendingPathComponent("\(bucket).json")
        try JSONEncoder().encode(Array(today)).write(to: file, options: .atomic)
        if today.count == 1 {
            let oldest = day(last.date.addingTimeInterval(-MemoryHistory.retention))
            for old in try files() where (Int(old.deletingPathExtension().lastPathComponent) ?? oldest) < oldest {
                try remove(old)
            }
        }
    }

    func clear() throws {
        for file in try files() { try remove(file) }
    }
}

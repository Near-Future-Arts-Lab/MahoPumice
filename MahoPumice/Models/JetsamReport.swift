import Foundation

/// 使用量の順位と、macOS が終了させたプロセスの reason は別々に読む。
struct JetsamReport: Identifiable, Sendable {
    enum Cause: String, Sendable {
        case limit = "プロセスの個別上限超過"
        case pressure = "Mac 全体のメモリ逼迫"
        case unknown = "判定できません"

        init(reason: String) {
            switch reason.lowercased() {
            case "per-process-limit", "highwater":
                self = .limit
            case "vm-pageshortage", "vm-compressor-space-shortage", "vm-compressor-thrashing",
                 "sustained-memory-pressure", "vm-pageout-starvation", "low-swap":
                self = .pressure
            default:
                self = .unknown
            }
        }
    }

    struct Termination: Identifiable, Sendable {
        let id: Int
        let name: String
        let coalition: Int?
        let reason: String
        var cause: Cause { Cause(reason: reason) }
    }

    struct Group: Identifiable, Sendable {
        let id: Int
        let coalition: Int?
        let name: String
        let count: Int
        let pages: Int64
        let bytes: Int64?
    }

    let id: URL
    let date: Date?
    let terminations: [Termination]
    let groups: [Group]
    let missingUsage: Int

    private struct Header: Decodable {
        let timestamp: String?
    }

    private struct Body: Decodable {
        struct Memory: Decodable { let pageSize: Int64? }
        struct Entry: Decodable {
            let name: String?
            let coalition: Int?
            let rpages: Int64?
            let reason: String?

            var groupID: Int? { coalition.flatMap { $0 > 0 ? $0 : nil } }

            var displayName: String {
                guard let name, !name.isEmpty else { return "名前不明" }
                return (name as NSString).lastPathComponent
            }
        }
        let date: String?
        let memoryStatus: Memory?
        let processes: [Entry]
    }

    init(data: Data, file: URL) throws {
        id = file
        let decoder = JSONDecoder()
        let body: Body
        var header: Header?
        // .ips の先頭行だけが独立した JSON になっている場合と、本文のみの場合がある。
        if let end = data.firstIndex(of: 10), let metadata = try? decoder.decode(Header.self, from: data[..<end]),
           data[end...].contains(where: { $0 > 32 }) {
            header = metadata
            body = try decoder.decode(Body.self, from: data[end...])
        } else {
            body = try decoder.decode(Body.self, from: data)
        }
        date = Self.parseDate(body.date) ?? Self.parseDate(header?.timestamp)
        terminations = body.processes.enumerated().compactMap { index, process in
            guard let reason = process.reason, !reason.isEmpty else { return nil }
            return Termination(id: index, name: process.displayName, coalition: process.groupID, reason: reason)
        }

        // 正の coalition 番号がないプロセス同士は合算しない。
        var buckets: [Int: [Body.Entry]] = [:]
        var missing = 0
        for (index, process) in body.processes.enumerated() {
            guard let pages = process.rpages, pages >= 0 else { missing += 1; continue }
            let key = process.groupID ?? -(index + 1)
            buckets[key, default: []].append(process)
        }
        var totals: [Group] = []
        for (key, members) in buckets {
            guard let largest = members.max(by: { ($0.rpages ?? 0) < ($1.rpages ?? 0) }) else { continue }
            var pages: Int64 = 0
            for member in members {
                let sum = pages.addingReportingOverflow(member.rpages ?? 0)
                guard !sum.overflow else { throw CocoaError(.fileReadCorruptFile) }
                pages = sum.partialValue
            }
            let bytes = body.memoryStatus?.pageSize.flatMap { size -> Int64? in
                let product = pages.multipliedReportingOverflow(by: size)
                return size > 0 && !product.overflow ? product.partialValue : nil
            }
            totals.append(Group(id: key, coalition: key > 0 ? key : nil, name: largest.displayName,
                                count: members.count, pages: pages, bytes: bytes))
        }
        missingUsage = missing
        groups = Array(totals.sorted { $0.pages == $1.pages ? $0.id < $1.id : $0.pages > $1.pages }.prefix(10))
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSS Z", "yyyy-MM-dd HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return try? Date(raw, strategy: .iso8601)
    }
}

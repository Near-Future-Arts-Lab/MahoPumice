import Foundation

/// 診断画面を開いたときだけ読み込む。本文や解析結果は保存しない。
actor JetsamLogReader {
    struct Result: Sendable {
        var reports: [JetsamReport] = []
        var unreadable = 0
        var invalid = 0
        var truncated = false
    }

    private let roots: [URL]

    init(roots: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
        URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
    ]) {
        self.roots = roots
    }

    func read() -> Result {
        var result = Result()
        var files: [(url: URL, modified: Date)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for root in roots {
            for folder in [root, root.appendingPathComponent("Retired")] {
                do {
                    guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                        result.unreadable += 1
                        break
                    }
                    let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                    for file in contents where file.lastPathComponent.hasPrefix("JetsamEvent") && file.pathExtension == "ips" {
                        guard let values = try? file.resourceValues(forKeys: keys),
                              values.isRegularFile == true, values.isSymbolicLink == false else {
                            result.unreadable += 1
                            continue
                        }
                        files.append((file, values.contentModificationDate ?? .distantPast))
                    }
                } catch CocoaError.fileReadNoSuchFile {
                    continue
                } catch {
                    result.unreadable += 1
                    break
                }
            }
        }

        let limit = 50
        let maxBytes = 8 * 1_024 * 1_024
        result.truncated = files.count > limit
        for file in files.sorted(by: { $0.modified > $1.modified }).prefix(limit) {
            if Task.isCancelled { break }
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: maxBytes + 1), data.count <= maxBytes,
                      let report = try? JetsamReport(data: data, file: file.url) else {
                    result.invalid += 1
                    continue
                }
                result.reports.append(report)
            } catch {
                result.unreadable += 1
            }
        }
        result.reports.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return result
    }
}

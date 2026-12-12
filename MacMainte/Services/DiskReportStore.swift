import Darwin
import Foundation
import MacMainteKit

/// パスを含む最後のレポートは設定とは別に、ユーザー専用のキャッシュにだけ保存する。
actor DiskReportStore {
    private let file: URL

    init(homeDirectory: String) {
        file = URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent("Library/Caches/MacMainte/last-report.json")
    }

    func load() -> DiskReport? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(DiskReport.self, from: data)
    }

    func save(_ report: DiskReport) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(report).write(to: file, options: .atomic)
    }

    func clear() throws {
        // ファイルだけを消す。同名のディレクトリがあっても中には入らない。
        if unlink(file.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

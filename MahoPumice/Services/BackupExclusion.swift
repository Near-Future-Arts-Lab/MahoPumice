import Foundation

protocol BackupExclusionManaging: Sendable {
    func readExclusion(_ path: String) throws -> Bool
    func setExcluded(_ path: String, _ excluded: Bool) throws
}

/// Time Machine の除外（tmutil addexclusion と同じ、フォルダ自体に付く印）
struct BackupExclusion: BackupExclusionManaging {
    func readExclusion(_ path: String) throws -> Bool {
        let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard let excluded = values.isExcludedFromBackup else { throw CocoaError(.fileReadUnknown) }
        return excluded
    }

    func setExcluded(_ path: String, _ excluded: Bool) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try url.setResourceValues(values)
    }
}

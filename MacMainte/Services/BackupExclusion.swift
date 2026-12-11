import Foundation

/// Time Machine の除外（tmutil addexclusion と同じ、フォルダ自体に付く印）
enum BackupExclusion {
    static func isExcluded(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup ?? false
    }

    static func setExcluded(_ path: String, _ excluded: Bool) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try url.setResourceValues(values)
    }
}

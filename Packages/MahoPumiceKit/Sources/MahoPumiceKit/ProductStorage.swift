import Darwin
import Foundation

/// 本体はユーザーのホーム、補助プログラムは / を基点にする。
public struct ProductStorage: Sendable {
    public let support: URL
    public let cache: URL
    private let oldSupport: URL
    private let oldCache: URL

    public init(homeDirectory: String) {
        let library = URL(fileURLWithPath: homeDirectory, isDirectory: true).appendingPathComponent("Library")
        support = library.appendingPathComponent("Application Support/Maho Pumice")
        cache = library.appendingPathComponent("Caches/Maho Pumice")
        oldSupport = library.appendingPathComponent("Application Support/MacMainte")
        oldCache = library.appendingPathComponent("Caches/MacMainte")
    }

    /// 完了印は消去可能なキャッシュの外に置き、消去済みの履歴を再び取り込まない。
    public func migrateUserFiles(validateState: (URL) throws -> Void) throws {
        try prepareDirectory(support)
        let marker = support.appendingPathComponent(".migrated-from-macmainte")
        guard try !exists(marker, type: .typeRegular) else { return }
        if try exists(oldSupport, type: .typeDirectory) {
            try copyIfMissing("state.json", from: oldSupport, to: support, validate: validateState)
        }
        if try exists(oldCache, type: .typeDirectory) {
            try prepareDirectory(cache)
            try copyIfMissing("last-report.json", from: oldCache, to: cache)
            try copyFiles(in: "Memory", from: oldCache, to: cache) { file in
                file.pathExtension == "json" && Int(file.deletingPathExtension().lastPathComponent) != nil
            }
        }
        try Data().write(to: marker, options: .atomic)
    }

    /// 管理台帳には全ユーザーの所有情報と書き込み途中の情報も入るため、内容を組み直さず引き継ぐ。
    public func prepareHelperStorage() throws {
        try prepareDirectory(support)
        let backups = support.appendingPathComponent("backups")
        try prepareDirectory(backups)
        let ledger = support.appendingPathComponent("spotlight-managed.json")
        let marker = support.appendingPathComponent(".migrated-from-macmainte")
        let hasLedger = try exists(ledger, type: .typeRegular)
        guard try !exists(marker, type: .typeRegular) else { return }
        if try exists(oldSupport, type: .typeDirectory) {
            if !hasLedger {
                try copyIfMissing("spotlight-managed.json", from: oldSupport, to: support)
            }
            try copyFiles(in: "backups", from: oldSupport, to: support) { file in
                file.lastPathComponent.hasPrefix("VolumeConfiguration-") && file.pathExtension == "plist"
            }
        }
        try Data().write(to: marker, options: .atomic)
    }

    private func copyFiles(in folder: String, from source: URL, to target: URL,
                           matching include: (URL) -> Bool) throws {
        let old = source.appendingPathComponent(folder)
        guard try exists(old, type: .typeDirectory) else { return }
        let destination = target.appendingPathComponent(folder)
        try prepareDirectory(destination)
        for file in try FileManager.default.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) where include(file) {
            try copyIfMissing(file.lastPathComponent, from: old, to: destination)
        }
    }

    private func copyIfMissing(_ name: String, from source: URL, to target: URL,
                               validate: (URL) throws -> Void = { _ in }) throws {
        let original = source.appendingPathComponent(name)
        let destination = target.appendingPathComponent(name)
        guard try !exists(destination, type: .typeRegular), try exists(original, type: .typeRegular) else { return }
        // 中断しても半端なファイルを移行済みと判定しない。moveItem は既存ファイルを置き換えない。
        let staging = target.appendingPathComponent(".import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.copyItem(at: original, to: staging)
        try validate(staging)
        try FileManager.default.moveItem(at: staging, to: destination)
    }

    private func prepareDirectory(_ directory: URL) throws {
        if try !exists(directory, type: .typeDirectory) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }

    /// 不在と読み取り失敗を区別する。特に root の移行ではリンクや他ユーザーが書ける場所を使わない。
    private func exists(_ url: URL, type: FileAttributeType) throws -> Bool {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
        guard attributes[.type] as? FileAttributeType == type,
              geteuid() != 0 || ((attributes[.ownerAccountID] as? NSNumber)?.uint32Value == 0 &&
                  ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o022 == 0)
        else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: url.path]) }
        return true
    }
}

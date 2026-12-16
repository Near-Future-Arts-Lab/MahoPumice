import Foundation
import MahoPumiceKit

struct CleanupFailures: Sendable {
    private(set) var count = 0
    private(set) var examples: [String] = []
    var isEmpty: Bool { count == 0 }

    mutating func append(_ description: @autoclosure () -> String) {
        count += 1
        if examples.count < 3 { examples.append(description()) }
    }

    mutating func merge(_ other: Self) {
        count += other.count
        examples.append(contentsOf: other.examples.prefix(3 - examples.count))
    }
}

enum ArtifactTrash {
    struct Result: Sendable {
        var movedPaths: Set<String> = []
        var failures = CleanupFailures()
        var cancelledAfter: Int?
        var moved: Int { movedPaths.count }

        func summary(for action: DiskAction) -> String {
            if let cancelledAfter {
                return "削除を中止しました。直下の \(cancelledAfter.formatted()) 件を削除済みです。処理途中のフォルダでは一部のファイルが削除されている場合があります。再スキャンしてください。"
            }
            var text = "\(moved) 件をゴミ箱に移動しました。"
            if action == .emptyTrash {
                text = moved > 0 ? "\(moved) か所のゴミ箱を空にしました。" : "ゴミ箱に項目が残っています。"
            } else if action == .clearCache {
                text = "\(moved) 件のキャッシュフォルダを空にしました。移動した項目はゴミ箱にあります。"
            }
            if !failures.isEmpty {
                text += "\n\(failures.count) 件を処理できませんでした。再スキャンして確認してください。\n"
                text += failures.examples.joined(separator: "\n")
            }
            return text
        }
    }

    static func move(
        _ items: [DiskCandidate],
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> Result {
        var result = Result()
        for item in items {
            do {
                let url = try item.validatedTrashURL()
                try trash(url)
                result.movedPaths.insert(item.path)
            } catch {
                result.failures.append("\(item.path)　\(error.localizedDescription)")
            }
        }
        return result
    }
}

enum DiskAction: CaseIterable, Sendable {
    case emptyTrash, clearCache, move, finder

    var title: String {
        switch self {
        case .emptyTrash: "ゴミ箱を空にする"
        case .clearCache: "キャッシュを削除"
        case .move: "ゴミ箱に移動"
        case .finder: "Finderで開く"
        }
    }
}

extension DiskCandidate {
    func action(restored: Bool, home: String = NSHomeDirectory()) -> DiskAction {
        if restored ? kind.isMovableArtifact : canMoveToTrash { return .move }
        guard isHomeCleanupFolder(home: home) else { return .finder }
        return kind == .trash ? .emptyTrash : .clearCache
    }
}

/// 保存済みのスキャン結果から外部ディスクの削除先を復元しない。
/// マウント中のローカルボリュームから、現在のユーザーのゴミ箱だけを取得する。
struct TrashVolume: Identifiable, Sendable {
    let id: String
    let name: String
    let isHome: Bool
    private(set) var bytes: Int64 = 0
    private(set) var issue: String?
    private(set) var isEmpty = true
    private let root: URL
    private var identity: Identity?

    private struct Identity: Equatable, Sendable {
        let uuid: String?
        let device: dev_t
        let inode: ino_t
        let created: Int
        let nanos: Int
    }

    static func discover() throws -> [Self] {
        var result = [try measure(root: FileManager.default.homeDirectoryForCurrentUser, isHome: true)]
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsReadOnlyKey]
        guard let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                                  options: [.skipHiddenVolumes]) else {
            throw CocoaError(.fileReadUnknown)
        }
        for volume in volumes.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            guard volume.deletingLastPathComponent().path == "/Volumes",
                  let values = try? volume.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true,
                  values.volumeIsReadOnly == false else { continue }
            result.append(try measure(root: volume, isHome: false))
        }
        return result
    }

    private func currentIdentity() throws -> Identity {
        let directory = try CleanupFolder.checkedDirectory(id)
        var mount = stat()
        guard lstat(root.path, &mount) == 0, mount.st_mode & S_IFMT == S_IFDIR,
              mount.st_dev == directory.st_dev else { throw CocoaError(.fileReadInvalidFileName) }
        let fresh = URL(fileURLWithPath: root.path, isDirectory: true)
        let uuid = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        return Identity(uuid: uuid, device: directory.st_dev, inode: directory.st_ino,
                        created: directory.st_birthtimespec.tv_sec, nanos: directory.st_birthtimespec.tv_nsec)
    }

    fileprivate func validate() throws {
        guard let identity, issue == nil, !isEmpty, try currentIdentity() == identity else {
            throw CocoaError(.fileReadInvalidFileName)
        }
    }

    static func measure(root: URL, isHome: Bool) throws -> Self {
        let path = root.appendingPathComponent(isHome ? ".Trash" : ".Trashes/\(getuid())").path
        var volume = Self(id: path, name: isHome ? "ホーム（~/.Trash）" : root.path, isHome: isHome, root: root)
        do {
            volume.identity = try volume.currentIdentity()
            try CleanupFolder.enumerate(path) { _, name in
                if name == ".DS_Store" { return true }
                volume.isEmpty = false
                return false
            }
            if !volume.isEmpty {
                let report = try DiskUsageScanner().scan(root: URL(fileURLWithPath: path))
                volume.bytes = report.root.bytes
                if report.skippedCount > 0 { volume.issue = "一部の項目を読み取れません" }
                if volume.issue == nil { try volume.validate() }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as POSIXError where error.code == .ENOENT && volume.identity == nil {
            // 未使用のディスクにゴミ箱は作成しない。
        } catch {
            volume.issue = error.localizedDescription
        }
        return volume
    }
}

/// 確認前に直下の項目を固定し、確認後に追加されたものは操作しない。
struct CleanupFolder: Sendable {
    struct Entry: Sendable {
        let name: String
        let inode: ino_t
        let seconds: Int
        let nanos: Int

        init(_ name: String, _ info: stat) {
            self.name = name
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    let path: String
    let kind: CleanupKind
    let volume: TrashVolume?
    let entries: [Entry]
    var preview: ArraySlice<Entry> { entries.prefix(100) }
    private let device: dev_t
    private let inode: ino_t

    fileprivate static func checkedDirectory(_ path: String) throws -> stat {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path == path else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return info
    }

    // 全件の名前を別配列に読み込まず、照合用の情報だけを順次保存する。
    fileprivate static func enumerate(_ path: String, visit: (Int32, String) throws -> Bool) throws {
        guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(dir) }
        let fd = dirfd(dir)
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let record = readdir(dir) else {
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return
            }
            let length = Int(record.pointee.d_namlen)
            let name = withUnsafeBytes(of: &record.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            guard let name else { throw CocoaError(.fileReadInvalidFileName) }
            if name == "." || name == ".." { continue }
            if try !visit(fd, name) { return }
        }
    }

    init(_ item: DiskCandidate, home: String = NSHomeDirectory(), progress: (Int) -> Void = { _ in }) throws {
        guard item.isHomeCleanupFolder(home: home) else { throw CocoaError(.fileReadInvalidFileName) }
        try self.init(path: item.path, kind: item.kind, volume: nil, progress: progress)
    }

    init(volume: TrashVolume, progress: (Int) -> Void) throws {
        try self.init(path: volume.id, kind: .trash, volume: volume, progress: progress)
    }

    private init(path: String, kind: CleanupKind, volume: TrashVolume?, progress: (Int) -> Void) throws {
        self.path = path
        self.kind = kind
        self.volume = volume
        try volume?.validate()
        let directory = try Self.checkedDirectory(self.path)

        device = directory.st_dev
        inode = directory.st_ino
        var snapshot: [Entry] = []
        try Self.enumerate(path) { fd, name in
            if kind == .trash && name == ".DS_Store" { return true }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == directory.st_dev else {
                throw CocoaError(.fileReadUnknown)
            }
            snapshot.append(Entry(name, info))
            progress(snapshot.count)
            return true
        }
        entries = snapshot
    }

    private static func removeDirectory(_ name: String, fd: Int32) throws {
        guard let state = removefile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { removefile_state_free(state) }
        // 直下に巨大なフォルダが1件しかない場合も、再帰削除の途中で中止できる。
        let check: removefile_callback_t = { _, _, _ in
            Int32(Task.isCancelled ? REMOVEFILE_STOP : REMOVEFILE_PROCEED)
        }
        guard removefile_state_set(state, UInt32(REMOVEFILE_STATE_CONFIRM_CALLBACK),
                                   unsafeBitCast(check, to: UnsafeRawPointer.self)) == 0,
              removefileat(fd, name, state, UInt32(REMOVEFILE_RECURSIVE)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try Task.checkCancellation()
    }

    func clean(progress: (Int, Int) -> Void = { _, _ in },
               trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws -> CleanupFailures {
        try volume?.validate()
        let directory = try Self.checkedDirectory(self.path)
        let fd = open(self.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var current = stat()
        guard directory.st_dev == device, directory.st_ino == inode,
              fstat(fd, &current) == 0, current.st_dev == device, current.st_ino == inode else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        var failures = CleanupFailures()
        var deleted = 0
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let path = self.path + "/" + entry.name
            do {
                var info = stat()
                guard fstatat(fd, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_dev == device, info.st_ino == entry.inode,
                      info.st_ctimespec.tv_sec == entry.seconds, info.st_ctimespec.tv_nsec == entry.nanos else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                if kind == .trash {
                    if info.st_mode & S_IFMT == S_IFDIR {
                        try Self.removeDirectory(entry.name, fd: fd)
                    } else if unlinkat(fd, entry.name, 0) != 0 {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    deleted += 1
                } else {
                    // trashItem は絶対パスを使うので、処理の途中で親が変わっていないかも確認する。
                    let parent = try Self.checkedDirectory(self.path)
                    var child = stat()
                    guard parent.st_dev == device, parent.st_ino == inode,
                          lstat(path, &child) == 0, child.st_dev == device, child.st_ino == entry.inode else {
                        throw CocoaError(.fileReadInvalidFileName)
                    }
                    try trash(URL(fileURLWithPath: path, isDirectory: info.st_mode & S_IFMT == S_IFDIR))
                }
            } catch {
                try Task.checkCancellation()
                failures.append("\(path)　\(error.localizedDescription)")
            }
            progress(index + 1, deleted)
        }
        if failures.isEmpty {
            try Self.enumerate(self.path) { _, name in
                if kind == .trash && name == ".DS_Store" { return true }
                failures.append("\(self.path) に新しい項目が残っています。")
                return false
            }
        }
        return failures
    }
}

struct DiskCleanup: Identifiable, Sendable {
    let id = UUID()
    let action: DiskAction
    let items: [DiskCandidate]
    let scannedAt: Date
    let folders: [CleanupFolder]

    init(action: DiskAction, items: [DiskCandidate], scannedAt: Date, progress: (Int) -> Void = { _ in }) throws {
        guard action != .finder, action != .emptyTrash, !items.isEmpty,
              items.allSatisfy({ $0.action(restored: true) == action }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        self.action = action
        self.items = items
        self.scannedAt = scannedAt
        folders = action == .move ? [] : try items.map { try CleanupFolder($0, progress: progress) }
    }

    var entryCount: Int { folders.reduce(0) { $0 + $1.entries.count } }

    // 各ディスクに1件ずつ表示枠を配り、件数の少ないディスクの余りは他へ回す。
    var previewCounts: [Int] {
        var counts = Array(repeating: 0, count: folders.count)
        var remaining = min(100, entryCount)
        while remaining > 0 {
            for index in folders.indices where counts[index] < folders[index].entries.count {
                counts[index] += 1
                remaining -= 1
                if remaining == 0 { break }
            }
        }
        return counts
    }

    init(volumes: [TrashVolume], scannedAt: Date, progress: (Int) -> Void = { _ in }) throws {
        guard !volumes.isEmpty, Set(volumes.map(\.id)).count == volumes.count else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        action = .emptyTrash
        items = []
        self.scannedAt = scannedAt
        var offset = 0
        folders = try volumes.map { volume in
            let folder = try CleanupFolder(volume: volume) { progress(offset + $0) }
            offset += folder.entries.count
            return folder
        }
    }

    func perform(restored: Bool, progress: (Int) -> Void = { _ in }) -> ArtifactTrash.Result {
        if action == .move {
            return ArtifactTrash.move(restored ? items.map { $0.reverified() } : items)
        }
        var result = ArtifactTrash.Result()
        var deleted = 0
        var processedBefore = 0
        for folder in folders {
            if Task.isCancelled {
                result.cancelledAfter = deleted
                break
            }
            let deletedBefore = deleted
            defer { processedBefore += folder.entries.count }
            do {
                let failures = try folder.clean(progress: { processed, removed in
                    deleted = deletedBefore + removed
                    progress(processedBefore + processed)
                })
                if failures.isEmpty { result.movedPaths.insert(folder.path) }
                result.failures.merge(failures)
            } catch is CancellationError {
                result.cancelledAfter = deleted
                break
            } catch {
                result.failures.append("\(folder.path)　\(error.localizedDescription)")
            }
        }
        return result
    }
}

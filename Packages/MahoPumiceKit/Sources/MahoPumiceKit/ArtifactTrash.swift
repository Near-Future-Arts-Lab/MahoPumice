import Darwin
import Foundation

/// 名前が一致しただけのフォルダやホームの固定ディレクトリは移動の対象にしない。
struct ArtifactIdentity: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let changed: Int
    private let nanoseconds: Int

    init?(path: String, kind: CleanupKind, attributes: stat) {
        let marker: String
        switch kind {
        case .next, .turbo, .modules: marker = "package.json"
        case .rustTarget: marker = "Cargo.toml"
        default: return nil
        }
        let parent = (path as NSString).deletingLastPathComponent
        var manifest = stat()
        guard (attributes.st_mode & S_IFMT) == S_IFDIR,
              attributes.st_uid == getuid(),
              lstat(parent + "/" + marker, &manifest) == 0, manifest.st_mode & S_IFMT == S_IFREG,
              DiskRules.artifact(at: path) == kind else { return nil }
        device = attributes.st_dev
        inode = attributes.st_ino
        changed = attributes.st_ctimespec.tv_sec
        nanoseconds = attributes.st_ctimespec.tv_nsec
    }
}

extension DiskCandidate {
    /// 操作の直前にリンクへの置き換えや再生成、プロジェクトの移動がないか確かめる。
    public func validatedTrashURL() throws -> URL {
        var current = stat()
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let identity, lstat(path, &current) == 0,
              url.resolvingSymlinksInPath().standardizedFileURL.path == path,
              ArtifactIdentity(path: path, kind: kind, attributes: current) == identity else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return url
    }
}

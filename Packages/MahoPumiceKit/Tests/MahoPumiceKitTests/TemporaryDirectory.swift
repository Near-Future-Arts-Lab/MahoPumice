import Foundation

/// テストごとに作って捨てる作業用フォルダ
final class TemporaryDirectory {
    let url: URL

    init() throws {
        // /var/folders は /private/var/folders へのシンボリックリンクなので、比較しやすいよう実体のパスにそろえる
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        url = base.appendingPathComponent("MahoPumiceKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var path: String { url.path }

    @discardableResult
    func makeDirectory(_ relativePath: String) throws -> String {
        let target = url.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target.path
    }

    func makeFile(_ relativePath: String, contents: String = "x") throws {
        let target = url.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: target, atomically: true, encoding: .utf8)
    }

    deinit {
        // chmod 000 にしたフォルダも消せるよう、権限を戻してから消す
        if let enumerator = FileManager.default.enumerator(atPath: url.path) {
            for case let relative as String in enumerator {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent(relative).path)
            }
        }
        try? FileManager.default.removeItem(at: url)
    }
}

import Darwin
import Foundation

/// メモリ診断で見つけた AI CLI に終了を要求する。
enum CommandTerminator {
    static func terminate(
        _ commands: [MemoryProcess],
        currentStart: (Int32) -> UInt64? = DevelopmentService.processStart,
        send: (Int32) -> Int32 = { kill($0, SIGTERM) }
    ) -> [String] {
        var seen = Set<Int32>()
        return commands.compactMap { command in
            guard seen.insert(command.id).inserted else { return nil }
            let title = "\(command.name)（PID \(command.id)）"
            // 計測から時間がたっているため、PID が別のプロセスに再利用されていないか直前に確かめる。
            guard command.isAICommand, let start = command.start, currentStart(command.id) == start else {
                return "\(title)　\(DevelopmentError.changed.localizedDescription)"
            }
            guard send(command.id) == 0 else { return "\(title)　終了を要求できませんでした。" }
            return "\(title)　終了を要求しました。"
        }
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var paths = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: paths))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { return nil }
        let path = withUnsafeBytes(of: paths.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : (path as NSString).abbreviatingWithTildeInPath
    }
}

import Darwin
import Foundation

enum DevelopmentError: LocalizedError {
    case unavailable(String)
    case timeOut
    case invalidOutput
    case changed

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        case .timeOut: "応答を待つ時間を超えました。状態を再確認してください。"
        case .invalidOutput: "実行情報を確認できませんでした。"
        case .changed: "対象が終了または変更されたため、停止を見送りました。"
        }
    }
}

enum DevelopmentCommand {
    /// メインスレッド外で実行。子の終了待ち・出力の読み取りの両方に上限を設ける。
    static func run(_ path: String, _ arguments: [String], timeout: Duration = .seconds(8)) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["LC_ALL": "C", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { throw DevelopmentError.invalidOutput }
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let deadline = ContinuousClock.now + timeout
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var output = Data()
        while ContinuousClock.now < deadline {
            let count = read(descriptor, &bytes, bytes.count)
            if count > 0 {
                guard output.count + count <= 4 * 1024 * 1024 else { throw DevelopmentError.invalidOutput }
                output.append(contentsOf: bytes.prefix(count))
            } else if count == 0, !process.isRunning {
                // lsof は該当なしで 1 を返す。
                if process.terminationStatus == 0 || (path == "/usr/sbin/lsof" && process.terminationStatus == 1) {
                    return String(decoding: output, as: UTF8.self)
                }
                throw DevelopmentError.unavailable("\((path as NSString).lastPathComponent) を実行できませんでした（終了コード \(process.terminationStatus)）。")
            } else if count == 0 || errno == EAGAIN || errno == EINTR {
                Thread.sleep(forTimeInterval: 0.02)
            } else {
                throw DevelopmentError.invalidOutput
            }
        }
        throw DevelopmentError.timeOut
    }
}

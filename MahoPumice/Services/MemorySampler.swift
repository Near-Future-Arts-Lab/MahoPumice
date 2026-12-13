import Darwin
import Foundation

enum MemorySampler {
    enum Failure: LocalizedError {
        case command(String, Int32)
        case empty

        var errorDescription: String? {
            switch self {
            case .command(let name, let status): "\(name) の実行に失敗しました（\(status)）"
            case .empty: "プロセスのメモリ使用量を読み取れませんでした。"
            }
        }
    }

    static func sample(event: MemoryPressure? = nil) throws -> MemorySnapshot {
        let date = Date()
        let pressure = event ?? currentPressure()
        let vm = virtualMemory()
        let swap = swapUsage()
        // top の MEM は物理フットプリント。共有メモリを重複計上しやすい RSS とは混ぜない。
        // -F と -R でフレームワークや個々のメモリマップの走査を省く。
        let names = try run("/bin/ps", ["-axo", "pid=,comm="])
        let table = try run("/usr/bin/top", ["-l", "1", "-F", "-R", "-stats", "pid,ppid,mem,command"])
        let processes = parse(table: table, names: names).map { process in
            var process = process
            if process.isAICommand { process.start = DevelopmentService.processStart(process.id) }
            return process
        }
        guard !processes.isEmpty else { throw Failure.empty }
        return MemorySnapshot(date: date, pressure: pressure, total: Int64(ProcessInfo.processInfo.physicalMemory),
                              used: vm?.used, compressed: vm?.compressed, swap: swap,
                              groups: MemoryGroup.aggregate(processes))
    }

    private static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.command((path as NSString).lastPathComponent, process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(table: String, names: String) -> [MemoryProcess] {
        var commands: [Int32: String] = [:]
        for line in names.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            commands[pid] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return table.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard fields.count == 4, let pid = Int32(fields[0]), pid > 0,
                  let parent = Int32(fields[1]), let bytes = memoryBytes(fields[2]) else { return nil }
            let command = commands[pid] ?? fields[3].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty else { return nil }
            return MemoryProcess(id: pid, parent: parent, command: command, bytes: bytes)
        }
    }

    private static func memoryBytes(_ text: Substring) -> Int64? {
        let token = text.last == "+" || text.last == "-" ? text.dropLast() : text
        guard let unit = token.last, let power = ["B", "K", "M", "G", "T"].firstIndex(of: String(unit)),
              let value = Double(token.dropLast()), value.isFinite, value >= 0 else { return nil }
        let multiplier = 1 << (10 * power)
        return Int64(exactly: (value * Double(multiplier)).rounded())
    }

    static func currentPressure() -> MemoryPressure {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return .unknown }
        return MemoryPressure(rawValue: Int(value)) ?? .unknown
    }

    private static func swapUsage() -> Int64? {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return Int64(usage.xsu_used)
    }

    static func virtualMemory() -> (used: Int64, compressed: Int64)? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Int64(getpagesize())
        let compressed = Int64(vm.compressor_page_count) * page
        // 除去可能なページとファイルキャッシュを除いた概算。
        let appPages = max(0, Int64(vm.internal_page_count) - Int64(vm.purgeable_count))
        return ((appPages + Int64(vm.wire_count)) * page + compressed, compressed)
    }
}

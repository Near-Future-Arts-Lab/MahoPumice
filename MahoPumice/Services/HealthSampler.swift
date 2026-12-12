import Darwin
import Foundation
import IOKit
import MahoPumiceKit

struct HealthSnapshot: Sendable {
    let date: Date
    let interval: TimeInterval
    let cpuPercent: Double?
    let io: DiskRate?
    let usedMemory: Int64?
    let pressure: MemoryPressure
    let space: VolumeSpace?
    let thermal: ProcessInfo.ThermalState
    var interrupted = false

    struct DiskRate: Sendable, Equatable {
        let read: Double
        let write: Double
    }
}

/// 負荷の測定には累積カウンタの差を使う。プロセス一覧やファイルの走査は不要。
struct HealthCounters: Sendable {
    struct CPU: Sendable {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32

        func percent(since old: Self) -> Double? {
            // host_cpu_load_info の各カウンタは UInt32 の上限で折り返す。
            let busy = Double(user &- old.user) + Double(system &- old.system) + Double(nice &- old.nice)
            let total = busy + Double(idle &- old.idle)
            return total > 0 ? busy / total * 100 : nil
        }
    }

    struct Disk: Sendable {
        let read: UInt64
        let write: UInt64
    }

    let date: Date
    let uptime: TimeInterval
    let cpu: CPU?
    let disks: [UInt64: Disk]

    func rate(since old: Self) -> HealthSnapshot.DiskRate? {
        let duration = uptime - old.uptime
        guard duration > 0, !disks.isEmpty, disks.keys == old.disks.keys else { return nil }
        var read = 0.0, write = 0.0
        for (id, disk) in disks {
            guard let previous = old.disks[id], disk.read >= previous.read, disk.write >= previous.write else { return nil }
            read += Double(disk.read - previous.read)
            write += Double(disk.write - previous.write)
        }
        return .init(read: read / duration, write: write / duration)
    }

    static func read() -> Self {
        Self(date: Date(), uptime: ProcessInfo.processInfo.systemUptime, cpu: readCPU(), disks: readDisks())
    }

    private static func readCPU() -> CPU? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPU(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    private static func readDisks() -> [UInt64: Disk] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var disks: [UInt64: Disk] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
                  let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, nil, 0)?
                    .takeRetainedValue() as? [String: NSNumber],
                  let read = stats["Bytes (Read)"], let write = stats["Bytes (Write)"] else { continue }
            disks[id] = Disk(read: read.uint64Value, write: write.uint64Value)
        }
        return disks
    }
}

enum HealthSampler {
    static func measure(since previous: HealthCounters? = nil) async -> (HealthSnapshot, HealthCounters) {
        await Task.detached(priority: .utility) {
            // 手動計測と作業終了の前後は同じ長さの独立した区間で比較する。
            let start = previous ?? HealthCounters.read()
            if previous == nil { try? await Task.sleep(for: .seconds(1)) }
            let end = HealthCounters.read()
            let duration = end.uptime - start.uptime
            let interrupted = duration <= 0 || duration > 90 || abs(end.date.timeIntervalSince(start.date) - duration) > 5
            let cpu = start.cpu.flatMap { end.cpu?.percent(since: $0) }
            let snapshot = HealthSnapshot(
                date: end.date, interval: duration, cpuPercent: interrupted ? nil : cpu,
                io: interrupted ? nil : end.rate(since: start),
                usedMemory: MemorySampler.virtualMemory()?.used, pressure: MemorySampler.currentPressure(),
                space: VolumeSpace(at: FileManager.default.homeDirectoryForCurrentUser),
                thermal: ProcessInfo.processInfo.thermalState, interrupted: interrupted
            )
            return (snapshot, end)
        }.value
    }
}

import Darwin
import Foundation

enum DevelopmentService {
    static func list(_ kind: DevelopmentItem.Kind) throws -> [DevelopmentItem] {
        switch kind {
        case .server:
            let table = try DevelopmentCommand.run("/usr/sbin/lsof", [
                "-nP", "-a", "-u", String(getuid()), "-iTCP", "-sTCP:LISTEN", "-Fpn"
            ])
            return listeners(table).compactMap { server(pid: $0.key, ports: $0.value) }
        case .container:
            let docker = try LocalDocker()
            let ids = try docker.run(["ls", "--quiet", "--no-trunc"]).split(whereSeparator: \.isNewline).map(String.init)
            guard !ids.isEmpty else { return [] }
            guard ids.allSatisfy(LocalDocker.validID) else { throw DevelopmentError.invalidOutput }
            return try docker.containers(ids)
        case .simulator:
            let json: String
            do {
                json = try DevelopmentCommand.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "--json"])
            } catch {
                throw DevelopmentError.unavailable("Xcode の simctl またはシミュレータサービスを利用できません。")
            }
            return try simulators(json)
        }
    }

    static func stop(
        _ targets: [DevelopmentItem],
        inspect: (DevelopmentItem.Kind) throws -> [DevelopmentItem] = list,
        send: (DevelopmentItem) throws -> Void = requestStop
    ) -> [String] {
        var seen = Set<String>()
        return targets.compactMap { target in
            guard seen.insert(target.id).inserted else { return nil }
            do {
                // 一括処理中にも終了・再起動しうるため、各操作の直前に再取得した対象だけを渡す。
                guard let current = try inspect(target.kind).first(where: { $0.id == target.id }) else {
                    throw DevelopmentError.changed
                }
                try send(current)
                return "\(target.title)　停止を要求しました。"
            } catch {
                return "\(target.title)　\(error.localizedDescription)"
            }
        }
    }

    private static func requestStop(_ item: DevelopmentItem) throws {
        switch item.target {
        case .server(let pid, let start):
            guard processStart(pid) == start else { throw DevelopmentError.changed }
            guard kill(pid, SIGTERM) == 0 else { throw DevelopmentError.unavailable("終了を要求できませんでした。") }
        case .container(let id):
            // Docker の既定の猶予時間後の強制終了を無効にする。CLI の待機だけを制限する。
            _ = try LocalDocker().run(["stop", "--signal", "SIGTERM", "--timeout", "-1", id])
        case .simulator(let id):
            _ = try DevelopmentCommand.run("/usr/bin/xcrun", ["simctl", "shutdown", id.uuidString])
        }
    }

    static func listeners(_ table: String) -> [Int32: Set<UInt16>] {
        var result: [Int32: Set<UInt16>] = [:]
        var pid: Int32?
        for line in table.split(whereSeparator: \.isNewline) {
            if line.first == "p" { pid = Int32(line.dropFirst()) }
            guard let pid, pid > 1, line.first == "n", let colon = line.lastIndex(of: ":"),
                  let port = UInt16(line[line.index(after: colon)...]), port >= 1024 else { continue }
            result[pid, default: []].insert(port)
        }
        return result
    }

    static func processStart(_ pid: Int32) -> UInt64? {
        guard pid > 1, pid != getpid(), getuid() != 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid(), info.pbi_start_tvsec > 0 else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func server(pid: Int32, ports: Set<UInt16>) -> DevelopmentItem? {
        guard let start = processStart(pid) else { return nil }
        var executable = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &executable, UInt32(executable.count)) > 0 else { return nil }
        let path = String(decoding: executable.prefix { $0 != 0 }, as: UTF8.self)
        var paths = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: paths))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { return nil }
        let directory = withUnsafeBytes(of: paths.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return server(pid: pid, start: start, executable: path, directory: directory, ports: ports)
    }

    private static func isRuntime(_ executable: String) -> Bool {
        let path = executable.lowercased()
        let parts = (path as NSString).pathComponents
        guard !path.hasPrefix("/system/"), let name = parts.last else { return false }
        let apps = parts.filter { $0.hasSuffix(".app") }
        if name == "python" || name == "python3" || name.wholeMatch(of: /python3\.[0-9]+/) != nil {
            // /usr/bin/python3 の実体は Xcode 同梱の Python。Python 自身も .app 形式の場合がある。
            let xcode = path.hasPrefix("/applications/xcode.app/contents/developer/library/frameworks/python3.framework/")
            let bundles = xcode ? Array(apps.dropFirst()) : apps
            if bundles.isEmpty { return true }
            return bundles == ["python.app"] && path.hasSuffix("/python.app/contents/macos/python")
                && parts.contains { ["python.framework", "python3.framework"].contains($0) }
        }
        return apps.isEmpty && ["node", "bun", "deno", "ruby", "php", "java", "dotnet", "workerd", "caddy"].contains(name)
    }

    static func server(pid: Int32, start: UInt64, executable: String, directory: String, ports: Set<UInt16>) -> DevelopmentItem? {
        let name = (executable as NSString).lastPathComponent
        // コマンド引数は取得しない。デスクトップアプリ内のランタイムやシステムサービスは候補から除く。
        let home = NSHomeDirectory()
        let library = home.lowercased() + "/library"
        let cwd = directory.lowercased()
        guard pid > 1, !ports.isEmpty,
              isRuntime(executable),
              !(cwd as NSString).pathComponents.contains(where: { $0.hasSuffix(".app") }),
              cwd != library, !cwd.hasPrefix(library + "/"),
              directory.hasPrefix(home + "/") || directory.hasPrefix("/Volumes/") || directory.hasPrefix("/private/tmp/")
        else { return nil }
        let portList = ports.sorted().map(String.init).joined(separator: ", ")
        return DevelopmentItem(target: .server(pid: pid, start: start), title: "\(name)　:\(portList)",
                               project: "PID \(pid)　\((directory as NSString).abbreviatingWithTildeInPath)",
                               startedAt: Date(timeIntervalSince1970: Double(start) / 1_000_000),
                               ports: ports.sorted(),
                               key: "tcp\0\(executable)\0\(directory)\0\(portList)", instance: "\(pid):\(start)")
    }

    static func simulators(_ json: String) throws -> [DevelopmentItem] {
        struct Device: Decodable {
            let name: String
            let udid: UUID
            let state: String
            let lastBootedAt: String?
        }
        struct Report: Decodable { let devices: [String: [Device]] }

        let report = try JSONDecoder().decode(Report.self, from: Data(json.utf8))
        var items: [DevelopmentItem] = []
        for (runtime, devices) in report.devices {
            for device in devices where device.state == "Booted" {
                let uuid = device.udid.uuidString
                guard let start = device.lastBootedAt.flatMap(timestamp) ?? lastBoot(device.udid) else {
                    throw DevelopmentError.unavailable("起動時刻を確認できないシミュレータがあります。")
                }
                let os = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
                items.append(DevelopmentItem(target: .simulator(device.udid), title: "\(device.name)（\(os)）",
                                             project: String(uuid.prefix(8)), startedAt: start,
                                             key: "sim:\(uuid)", instance: String(start.timeIntervalSince1970)))
            }
        }
        return items
    }

    private static func lastBoot(_ uuid: UUID) -> Date? {
        struct DeviceState: Decodable { let lastBootedAt: Date }
        let path = "Library/Developer/CoreSimulator/Devices/\(uuid.uuidString)/device.plist"
        let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: path)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(DeviceState.self, from: data).lastBootedAt
    }

    static func timestamp(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

private struct LocalDocker {
    let executable: String
    let socket: String

    init() throws {
        let paths = ["/Applications/Docker.app/Contents/Resources/bin/docker", "/opt/homebrew/bin/docker", "/usr/local/bin/docker"]
        guard let binary = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw DevelopmentError.unavailable("Docker CLI が見つかりません。")
        }
        executable = binary
        // DOCKER_HOST や CLI の既定のコンテキストは使わず、この Mac のソケットだけに限定する。
        let candidates = [NSHomeDirectory() + "/.docker/run/docker.sock", "/var/run/docker.sock"]
        guard let path = candidates.first(where: FileManager.default.fileExists(atPath:)) else {
            throw DevelopmentError.unavailable("ローカルの Docker ソケットが見つかりません。")
        }
        socket = path
    }

    func run(_ arguments: [String]) throws -> String {
        try DevelopmentCommand.run(executable, ["--host", "unix://" + socket, "container"] + arguments)
    }

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.allSatisfy { $0.isHexDigit && $0.isASCII }
    }

    func containers(_ ids: [String]) throws -> [DevelopmentItem] {
        // inspect の生データには環境変数等が含まれるため、必要なフィールドだけを CLI 側で選ぶ。
        let format = #"""
        {{if .State.Running}}{"id":{{json .Id}},"name":{{json .Name}},"started":{{json .State.StartedAt}},"project":{{if .Config.Labels}}{{json (index .Config.Labels "com.docker.compose.project")}}{{else}}null{{end}},"ports":{{json .NetworkSettings.Ports}}}{{end}}
        """#
        let output = try run(["inspect", "--format", format] + ids)
        return try DevelopmentService.containers(output, socket: socket)
    }
}

extension DevelopmentService {
    static func containers(_ json: String, socket: String) throws -> [DevelopmentItem] {
        struct Binding: Decodable { let HostPort: String }
        struct Row: Decodable {
            let id: String
            let name: String
            let started: String
            let project: String?
            let ports: [String: [Binding]?]?
        }

        return try json.split(whereSeparator: \.isNewline).map { line in
            let row = try JSONDecoder().decode(Row.self, from: Data(line.utf8))
            guard LocalDocker.validID(row.id), let start = timestamp(row.started) else { throw DevelopmentError.invalidOutput }
            let ports = Set((row.ports ?? [:]).values.flatMap { ($0 ?? []).compactMap { UInt16($0.HostPort) } })
            let name = row.name.hasPrefix("/") ? String(row.name.dropFirst()) : row.name
            let portList = ports.isEmpty ? "公開ポートなし" : ":" + ports.sorted().map(String.init).joined(separator: ", ")
            let project = [row.project ?? "", String(row.id.prefix(12))].filter { !$0.isEmpty }.joined(separator: "　")
            return DevelopmentItem(target: .container(row.id), title: "\(name)　\(portList)",
                                   project: project, startedAt: start, ports: ports.sorted(),
                                   key: "docker\0\(socket)\0\(row.id)", instance: row.started)
        }
    }
}

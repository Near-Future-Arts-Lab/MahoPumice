import Testing
@testable import MahoPumiceKit

@Suite("ProcessListParser")
struct ProcessListParserTests {
    @Test("番号、CPU 時間、実行ファイルのパスを読む")
    func parsesLine() {
        let samples = ProcessListParser.parse(
            "  740   0:53.38 /System/Library/PrivateFrameworks/iCloudDriveCore.framework/Versions/A/Support/bird\n"
        )

        #expect(samples.count == 1)
        #expect(samples.first?.pid == 740)
        #expect(isClose(samples.first?.cpuSeconds, 53.38))
        #expect(samples.first?.name == "bird")
    }

    @Test("60分を超える CPU 時間も分:秒で読む")
    func parsesLongCPUTime() {
        let samples = ProcessListParser.parse("  482 151:43.56 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer")

        #expect(isClose(samples.first?.cpuSeconds, 151 * 60 + 43.56))
    }

    @Test("空白を含むパスもそのまま読む")
    func parsesPathWithSpaces() {
        let path = "/Library/Application Support/org.pqrs/Karabiner-VirtualHIDDevice-Daemon.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
        let samples = ProcessListParser.parse("  596   5:55.94 \(path)")

        #expect(samples.first?.executablePath == path)
        #expect(samples.first?.name == "Karabiner-VirtualHIDDevice-Daemon")
    }

    @Test("形が合わない行は飛ばす")
    func skipsMalformedLines() {
        let output = """
              PID      TIME COMMAND
            abc   0:01.00 /bin/a
               12   x:yy /bin/b
               13   0:01.00

               14   0:02.50 /bin/c
            """
        let samples = ProcessListParser.parse(output)

        #expect(samples.map(\.pid) == [14])
    }

    private func isClose(_ value: Double?, _ expected: Double) -> Bool {
        guard let value else { return false }
        return abs(value - expected) < 0.001
    }
}

@Suite("WatchedProcesses")
struct WatchedProcessesTests {
    @Test("Spotlight・iCloud・写真の常駐プロセスは名前の完全一致で見る")
    func matchesExactNames() {
        for name in ["mds", "mds_stores", "corespotlightd", "bird", "cloudd", "fileproviderd", "mediaanalysisd", "photoanalysisd"] {
            #expect(WatchedProcesses.contains(name), "\(name)")
        }
        #expect(!WatchedProcesses.contains("birdd"))
        #expect(!WatchedProcesses.contains("Finder"))
    }

    @Test("版によって名前の後ろが変わるものは前方一致で見る")
    func matchesPrefixes() {
        for name in ["mdworker", "mdworker_shared", "spotlightknowledged.importer", "intelligenceplatformd", "knowledgeconstructiond"] {
            #expect(WatchedProcesses.contains(name), "\(name)")
        }
    }
}

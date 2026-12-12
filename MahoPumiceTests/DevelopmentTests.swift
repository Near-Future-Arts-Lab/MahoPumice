import Foundation
import Testing

@Suite("開発環境の整理")
struct DevelopmentTests {
    @Test("IPv4・IPv6 の重複ポートをまとめ、システム予約ポートや不正な PID は除く")
    func listeners() {
        let table = """
        p1
        n*:9000
        p123
        f8
        n127.0.0.1:3000
        n[::1]:3000
        n*:5173
        p125
        n*:80
        p126
        n*:99999
        p-1
        n*:4000
        """
        #expect(DevelopmentService.listeners(table) == [123: [3000, 5173]])
    }

    @Test("システム・アプリの待受を除外し、プロジェクトや起動時刻の変更時は停止しない")
    func stop() throws {
        func server(_ path: String = "/opt/homebrew/bin/node", _ directory: String = "/Sites/app",
                    _ start: UInt64 = 1) -> DevelopmentItem? {
            DevelopmentService.server(pid: 53, start: start, executable: path,
                                      directory: NSHomeDirectory() + directory, ports: [5173])
        }
        #expect(server("/Applications/Editor.app/Contents/bin/node") == nil)
        #expect(server("/Applications/Editor.APP/Contents/bin/node") == nil)
        #expect(server("/Applications/MyPython.app/Contents/MacOS/python") == nil)
        #expect(server("/Applications/Python.app/Contents/MacOS/Python") == nil)
        #expect(server("/Applications/Editor.app/Python.framework/Resources/Python.app/Contents/MacOS/Python") == nil)
        #expect(server("/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python") != nil)
        #expect(server("/opt/homebrew/Cellar/python/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python") != nil)
        #expect(server("/System/Library/bin/python3") == nil)
        #expect(server("/usr/bin/other") == nil)
        #expect(server("/usr/bin/php", "/Library/Services") == nil)
        #expect(server("/usr/bin/php", "/Library") == nil)
        #expect(server("/usr/bin/php", "/Sites/Editor.App") == nil)
        #expect(server("/usr/bin/php", "/Sites/Editor.APP/foo") == nil)
        let original = try #require(server())
        let restarted = try #require(server("/opt/homebrew/bin/node", "/Sites/app", 2))
        let other = try #require(server("/opt/homebrew/bin/node", "/Sites/other"))
        #expect(original.presetKey == restarted.presetKey)
        #expect(original.presetKey != other.presetKey)
        #expect(!original.presetKey.contains("Sites"))
        var sent: [String] = []
        let results = DevelopmentService.stop([original, original, restarted, other],
                                               inspect: { _ in [original] }, send: { sent.append($0.id) })
        #expect(sent == [original.id])
        #expect(results.filter { $0.contains("見送り") }.count == 2)
    }

    @Test("Docker の公開先ポートを重複なく表示し、同じコンテナの再起動を検出する")
    func docker() throws {
        let json = """
        {"id":"\(String(repeating: "a", count: 64))","name":"/site-web-1","started":"2026-11-14T02:00:00.123456789Z","project":"site","ports":{"80/tcp":[{"HostPort":"8080"},{"HostPort":"8080"}],"443/tcp":null}}
        """
        let first = try #require(DevelopmentService.containers(json, socket: "local").first)
        let next = json.replacingOccurrences(of: "123456789", with: "223456789")
        let second = try #require(DevelopmentService.containers(next, socket: "local").first)
        #expect(first.title == "site-web-1　:8080")
        #expect(first.detail.contains("site"))
        #expect(first.id != second.id)
        #expect(first.presetKey == second.presetKey)
        let invalid = json.replacingOccurrences(of: String(repeating: "a", count: 64), with: "--all")
        #expect(throws: DevelopmentError.self) { try DevelopmentService.containers(invalid, socket: "local") }
    }

    @Test("起動中のデバイスだけを表示し、シミュレータ再起動は区別する")
    func simulators() throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[
        {"name":"Phone","state":"Shutdown","udid":"F4ABA888-B6F7-46ED-888C-27167B614C62"},
        {"name":"Phone","state":"Booted","udid":"ECF7F15D-8226-4183-AE28-0565285AA828","lastBootedAt":"2026-10-02T01:12:14Z"}
        ]}}
        """
        let items = try DevelopmentService.simulators(json)
        let item = try #require(items.first)
        let next = try #require(DevelopmentService.simulators(json.replacingOccurrences(of: "14Z", with: "15Z")).first)
        #expect(items.count == 1)
        #expect(item.project == "ECF7F15D")
        #expect(item.id != next.id)
        #expect(item.presetKey == next.presetKey)
    }
}

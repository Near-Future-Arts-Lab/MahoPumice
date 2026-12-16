import Foundation
import MahoPumiceKit
import Testing

@Suite("成果物の個別移動")
struct ArtifactTrashTests {
    @Test("置き換えられた項目と固定パスを操作せず、成功と失敗を個別に報告する")
    func partialFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        for path in ["project/node_modules", "project/.next", "project/.turbo", "Library/Caches"] {
            let folder = root.appendingPathComponent(path)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4096).write(to: folder.appendingPathComponent("test"))
        }
        try Data().write(to: root.appendingPathComponent("project/package.json"))
        let report = try DiskUsageScanner(home: root.path, minimumCandidateBytes: 1).scan(root: root)
        try fm.moveItem(at: root.appendingPathComponent("project/.next"), to: root.appendingPathComponent("moved"))
        var calls: [String] = []
        let result = ArtifactTrash.move(report.candidates) { url in
            calls.append(url.lastPathComponent)
            if url.lastPathComponent == ".turbo" { throw CocoaError(.fileWriteNoPermission) }
        }
        #expect(calls.sorted() == [".turbo", "node_modules"])
        #expect(result.movedPaths == [root.appendingPathComponent("project/node_modules").path])
        #expect(result.failures.count == 3)
    }
}

extension ArtifactTrashTests {
    @Test("確認後の追加・置換を残し、ゴミ箱内のリンク先には触れない")
    func trashSnapshot() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? fm.removeItem(at: home) }
        let trash = home.appendingPathComponent(".Trash")
        try fm.createDirectory(at: trash.appendingPathComponent("dir"), withIntermediateDirectories: true)
        let data = Data(repeating: 1, count: 4096)
        for name in ["dir/data", "old", ".hidden"] { try data.write(to: trash.appendingPathComponent(name)) }
        let outside = home.appendingPathComponent("outside")
        try data.write(to: outside)
        try fm.createSymbolicLink(at: trash.appendingPathComponent("link"), withDestinationURL: outside)
        let report = try DiskUsageScanner(home: home.path, minimumCandidateBytes: 1).scan(root: home)
        let item = try #require(report.candidates.first { $0.kind == .trash })
        #expect(item.action(restored: true) == .finder)
        #expect(item.action(restored: true, home: home.path) == .emptyTrash)
        #expect(throws: (any Error).self) { try CleanupFolder(item) }
        let plan = try CleanupFolder(item, home: home.path)
        try data.write(to: trash.appendingPathComponent("new"))
        try data.write(to: trash.appendingPathComponent("old"), options: .atomic)
        let failures = try plan.clean()
        #expect(failures.count == 1)
        #expect(try fm.contentsOfDirectory(atPath: trash.path).sorted() == ["new", "old"])
        #expect(try Data(contentsOf: outside) == data)
        let retry = try CleanupFolder(item, home: home.path)
        #expect(try retry.clean().isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    @Test("キャッシュの中身だけを移動し、要確認の項目とリンクに置き換えた親を拒否する")
    func cacheScope() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? fm.removeItem(at: home) }
        for name in ["Library/Caches", ".cache/huggingface", "Downloads", ".cache/tool"] {
            let folder = home.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4096).write(to: folder.appendingPathComponent("data"))
        }
        let report = try DiskUsageScanner(home: home.path, minimumCandidateBytes: 1).scan(root: home)
        let caches = report.candidates.filter { $0.action(restored: false, home: home.path) == .clearCache }
        #expect(Set(caches.map(\.kind)) == [.appCaches, .toolCache])
        for item in report.candidates where item.kind.needsReview {
            #expect(throws: (any Error).self) { try CleanupFolder(item, home: home.path) }
        }
        let item = try #require(caches.first { $0.kind == .appCaches })
        let plan = try CleanupFolder(item, home: home.path)
        var calls: [String] = []
        let failures = try plan.clean(trash: { url in
            calls.append(url.path)
            try fm.moveItem(at: url, to: home.appendingPathComponent("saved"))
        })
        #expect(failures.isEmpty)
        #expect(calls == [item.path + "/data"])
        try fm.moveItem(atPath: item.path, toPath: item.path + ".old")
        try fm.createSymbolicLink(atPath: item.path, withDestinationPath: item.path + ".old")
        #expect(throws: (any Error).self) { try plan.clean(trash: { _ in Issue.record("unexpected move") }) }
    }
}

extension ArtifactTrashTests {
    @Test("100件を超えるゴミ箱で表示範囲と準備・削除のキャンセルを確認する")
    func largeTrash() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? fm.removeItem(at: home) }
        let trash = home.appendingPathComponent(".Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let count = 1001
        for i in 0..<count {
            try Data([1]).write(to: trash.appendingPathComponent(String(i)))
        }
        let report = try DiskUsageScanner(home: home.path, minimumCandidateBytes: 1).scan(root: home)
        let item = try #require(report.candidates.first { $0.kind == .trash })
        let preparing = Task.detached {
            try CleanupFolder(item, home: home.path) { seen in
                if seen == 50 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await preparing.value }
        var seen = 0
        let folder = try CleanupFolder(item, home: home.path) { seen = $0 }
        #expect(seen == count)
        #expect(folder.preview.count == 100)
        #expect(folder.entries.count - folder.preview.count == count - 100)
        let second = home.appendingPathComponent("SD")
        let external = second.appendingPathComponent(".Trashes/\(getuid())")
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try Data([1]).write(to: external.appendingPathComponent("data"))
        let combined = try DiskCleanup(volumes: [
            TrashVolume.measure(root: home, isHome: true),
            TrashVolume.measure(root: second, isHome: false)
        ], scannedAt: Date())
        #expect(combined.previewCounts == [99, 1])
        let deleting = Task.detached {
            try folder.clean(progress: { processed, removed in
                if processed == 111 {
                    #expect(removed == 111)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
        }
        await #expect(throws: CancellationError.self) { try await deleting.value }
        let remaining = try fm.contentsOfDirectory(atPath: trash.path)
        #expect(Set(remaining) == Set(folder.entries.dropFirst(111).map(\.name)))
    }
}

extension ArtifactTrashTests {
    @Test("複数ディスクの容量と処理件数を分け、選択外のゴミ箱には触れない")
    func volumeSelection() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? fm.removeItem(at: base) }
        let roots = ["home", "SD", "other"].map { base.appendingPathComponent($0) }
        let volumes = try roots.enumerated().map { index, root in
            let folder = root.appendingPathComponent(index == 0 ? ".Trash" : ".Trashes/\(getuid())")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(".DS_Store"))
            for i in 0...index {
                try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("item-\(i)"))
            }
            return try TrashVolume.measure(root: root, isHome: index == 0)
        }
        #expect(volumes.allSatisfy { !$0.isEmpty && $0.issue == nil && $0.bytes > 0 })
        #expect(volumes[1].bytes > volumes[0].bytes)
        #expect(throws: (any Error).self) { try DiskCleanup(volumes: [volumes[0], volumes[0]], scannedAt: Date()) }
        var preparation: [Int] = []
        let plan = try DiskCleanup(volumes: Array(volumes.prefix(2)), scannedAt: Date()) { preparation.append($0) }
        #expect(preparation == [1, 2, 3])
        #expect(plan.entryCount == 3)
        #expect(plan.previewCounts == [1, 2])
        var progress: [Int] = []
        let result = plan.perform(restored: false) { progress.append($0) }
        #expect(progress == preparation)
        #expect(result.movedPaths == [volumes[0].id, volumes[1].id])
        #expect(result.failures.isEmpty)
        #expect(try TrashVolume.measure(root: roots[1], isHome: false).isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: volumes[2].id).count == 4)
    }

    @Test("ディスクの差し替えやゴミ箱へのリンクを検出した場合は削除しない")
    func volumeReplacement() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("SD")
        let trash = root.appendingPathComponent(".Trashes/\(getuid())")
        let file = trash.appendingPathComponent("file")
        let saved = base.appendingPathComponent("old")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data([1]).write(to: file)
        let volume = try TrashVolume.measure(root: root, isHome: false)
        let plan = try DiskCleanup(volumes: [volume], scannedAt: Date())
        try fm.moveItem(at: root, to: saved)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data([2]).write(to: file)
        #expect(throws: (any Error).self) { try DiskCleanup(volumes: [volume], scannedAt: Date()) }
        let result = plan.perform(restored: false)
        #expect(result.moved == 0)
        #expect(result.failures.count == 1)
        #expect(try Data(contentsOf: file) == Data([2]))
        try fm.moveItem(at: root, to: base.appendingPathComponent("new"))
        try fm.createSymbolicLink(at: root, withDestinationURL: saved)
        #expect(try TrashVolume.measure(root: root, isHome: false).issue != nil)
    }
}

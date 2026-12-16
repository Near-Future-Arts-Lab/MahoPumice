import Foundation

public enum CleanupKind: String, CaseIterable, Codable, Sendable {
    case appCaches, logs, npm, pnpm, bun, gradle, cargo, goModules, derivedData, deviceSupport
    case simulatorCache, toolCache, next, turbo, rustTarget
    case modules, simulators, archives, android, avd, docker, ollama, huggingFace, lmStudio, trash, downloads

    public var needsReview: Bool {
        switch self {
        case .modules, .simulators, .archives, .android, .avd, .docker, .ollama, .huggingFace,
             .lmStudio, .trash, .downloads: true
        default: false
        }
    }
}

enum DiskRules {
    // 固定の場所は選択したスキャン起点にかかわらずホーム基準でのみ判定する。
    private static let locations: [String: CleanupKind] = [
        "Library/Caches": .appCaches, "Library/Logs": .logs, ".npm/_cacache": .npm,
        "Library/pnpm/store": .pnpm, ".bun/install/cache": .bun, ".gradle/caches": .gradle,
        ".cargo/registry": .cargo, "go/pkg/mod": .goModules,
        "Library/Developer/Xcode/DerivedData": .derivedData,
        "Library/Developer/CoreSimulator/Caches": .simulatorCache,
        "Library/Developer/CoreSimulator/Devices": .simulators,
        "Library/Developer/Xcode/Archives": .archives, "Library/Android/sdk": .android,
        ".android/avd": .avd, "Library/Containers/com.docker.docker": .docker,
        ".ollama/models": .ollama, ".cache/huggingface": .huggingFace,
        ".lmstudio/models": .lmStudio, ".Trash": .trash, "Downloads": .downloads,
    ]

    static func relative(_ path: String, to root: String) -> String? {
        if path == root { return "" }
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func match(_ path: String, home: String, depth: Int) -> CleanupKind? {
        if let relative = relative(path, to: home) {
            if let kind = locations[relative] { return kind }
            if relative.hasSuffix("DeviceSupport"),
               (relative as NSString).deletingLastPathComponent == "Library/Developer/Xcode" { return .deviceSupport }
            if relative.hasPrefix(".cache/"), (relative as NSString).deletingLastPathComponent == ".cache" { return .toolCache }
            guard !relative.hasPrefix("."), !relative.hasPrefix("Library/") else { return nil }
        }
        guard depth <= 7 else { return nil }
        return artifact(at: path)
    }

    static func artifact(at path: String) -> CleanupKind? {
        guard path.hasSuffix("/node_modules") || path.hasSuffix("/.next")
            || path.hasSuffix("/.turbo") || path.hasSuffix("/target") else { return nil }
        let components = (path as NSString).pathComponents
        guard !components.dropLast().contains(where: {
            [".git", "node_modules", ".next", ".turbo"].contains($0) || $0.hasSuffix(".app")
        }) else { return nil }
        switch components.last {
        case "node_modules": return .modules
        case ".next": return .next
        case ".turbo": return .turbo
        case "target":
            let manifest = (path as NSString).deletingLastPathComponent + "/Cargo.toml"
            return FileManager.default.fileExists(atPath: manifest) ? .rustTarget : nil
        default: return nil
        }
    }
}

extension DiskCandidate {
    /// 保存済みレポートの種類だけでは操作を許可しない。
    public func isHomeCleanupFolder(home: String = NSHomeDirectory()) -> Bool {
        guard !path.utf8.contains(0), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              DiskRules.match(path, home: home, depth: 0) == kind else { return false }
        switch kind {
        case .trash, .appCaches, .npm, .bun, .gradle, .simulatorCache, .toolCache, .derivedData: return true
        default: return false
        }
    }
}

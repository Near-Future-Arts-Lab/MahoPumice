import AppKit
import MahoPumiceKit
import ServiceManagement

struct ResidentItem: Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case login = "ログイン時の候補"
        case background = "バックグラウンド設定"
        case running = "実行中のアプリ"
    }

    let id: String
    let kind: Kind
    let name: String
    let detail: String
    let status: String
}

struct ResidentInventory: Sendable {
    var items: [ResidentItem] = []
    var unreadable = 0

    static func registrations() -> Self {
        let helper = SMAppService.daemon(plistName: HelperConstants.launchDaemonPlistName)
        var result = Self(items: [
            ResidentItem(id: "main", kind: .login, name: "MahoPumice", detail: "ログイン時に起動",
                         status: label(SMAppService.mainApp.status)),
            ResidentItem(id: "helper", kind: .background, name: "MahoPumiceHelper", detail: "Spotlight の補助プログラム",
                         status: label(helper.status)),
        ])
        let home = FileManager.default.homeDirectoryForCurrentUser
        result.read(home.appendingPathComponent("Library/LaunchAgents"), source: "このユーザーの LaunchAgent")
        result.read(URL(fileURLWithPath: "/Library/LaunchAgents"), source: "全ユーザーの LaunchAgent")
        result.read(URL(fileURLWithPath: "/Library/LaunchDaemons"), source: "Mac 全体の LaunchDaemon", daemon: true)
        return result
    }

    // plist の存在・実行条件・登録状態のどれも、実際に動作中であることを意味しない。
    // ラベルと起動条件だけを読み、引数や環境変数は一覧に含めない。
    mutating func read(_ directory: URL, source: String, daemon: Bool = false,
                       status: (URL) -> SMAppService.Status = SMAppService.statusForLegacyPlist(at:)) {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles
            )
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            unreadable += 1
            return
        }
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "plist" {
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: file),
                  let job = try? PropertyListDecoder().decode(LaunchJob.self, from: data),
                  !job.name.isEmpty else {
                unreadable += 1
                continue
            }
            let kind: ResidentItem.Kind = !daemon && job.startsOnLoad ? .login : .background
            items.append(ResidentItem(id: file.path, kind: kind, name: job.name,
                                      detail: job.startsOnLoad ? "\(source)・読み込み時に起動" : source,
                                      status: Self.label(status(file))))
        }
    }

    @MainActor
    static func running() -> [ResidentItem] {
        NSWorkspace.shared.runningApplications.compactMap { app -> ResidentItem? in
            guard !app.isTerminated, app.processIdentifier > 0, app.activationPolicy != .regular,
                  let name = app.localizedName ?? app.bundleIdentifier else { return nil }
            return ResidentItem(id: "pid-\(app.processIdentifier)", kind: .running, name: name,
                                detail: app.bundleIdentifier ?? "識別子なし", status: "実行中　PID \(app.processIdentifier)")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func label(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: "許可済み"
        case .requiresApproval: "要許可"
        case .notRegistered: "未登録"
        case .notFound: "登録状態不明"
        @unknown default: "登録状態不明"
        }
    }

    private struct LaunchJob: Decodable {
        let name: String
        let startsOnLoad: Bool

        enum CodingKeys: String, CodingKey { case label = "Label", run = "RunAtLoad", keep = "KeepAlive" }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .label)
            // SuccessfulExit の判定には初回起動が必要。false の場合も RunAtLoad を暗黙に有効にする。
            enum Condition: String, CodingKey { case successfulExit = "SuccessfulExit" }
            let conditions = try? fields.nestedContainer(keyedBy: Condition.self, forKey: .keep)
            let successfulExit = try? conditions?.decode(Bool.self, forKey: .successfulExit)
            let keep = try? fields.decode(Bool.self, forKey: .keep)
            startsOnLoad = try fields.decodeIfPresent(Bool.self, forKey: .run) == true || keep == true || successfulExit != nil
        }
    }
}

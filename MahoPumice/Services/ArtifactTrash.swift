import Foundation
import MahoPumiceKit

enum ArtifactTrash {
    struct Result: Sendable {
        var moved = 0
        var failures: [String] = []

        var summary: String {
            var text = "\(moved) 件をゴミ箱に移動しました。"
            if !failures.isEmpty {
                text += "\n\(failures.count) 件を移動できませんでした。再スキャンして確認してください。\n"
                text += failures.prefix(3).joined(separator: "\n")
            }
            return text
        }
    }

    static func move(
        _ items: [DiskCandidate],
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> Result {
        var result = Result()
        for item in items {
            do {
                let url = try item.validatedTrashURL()
                try trash(url)
                result.moved += 1
            } catch {
                result.failures.append("\(item.path)　\(error.localizedDescription)")
            }
        }
        return result
    }
}

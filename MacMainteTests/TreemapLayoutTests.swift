import Foundation
import Testing

@Suite("ツリーマップ")
struct TreemapLayoutTests {
    @Test("面積比を保ち、重ならずに領域に収まる", arguments: [
        CGSize(width: 620, height: 350), CGSize(width: 260, height: 480)
    ])
    func proportional(_ size: CGSize) throws {
        let sizes: [Int64] = [51, 26, 8, 4, 1, 10]
        let rects = TreemapLayout.rectangles(for: sizes, in: size)
        try #require(rects.count == sizes.count)
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
        for (i, rect) in rects.enumerated() {
            #expect(bounds.contains(rect))
            let expected = size.width * size.height * CGFloat(sizes[i]) / 100
            #expect(abs(rect.width * rect.height - expected) < 0.01)
            #expect(!rects.prefix(i).contains { $0.intersects(rect.insetBy(dx: 0.01, dy: 0.01)) })
        }
    }
}

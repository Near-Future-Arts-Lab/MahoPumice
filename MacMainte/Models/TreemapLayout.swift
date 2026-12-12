import Foundation

/// disk-report の squarify。面積を保ちながら、長辺と短辺の比が悪化する直前で行を区切る。
enum TreemapLayout {
    static func rectangles(for bytes: [Int64], in size: CGSize) -> [CGRect] {
        guard !bytes.isEmpty, bytes.allSatisfy({ $0 > 0 }), size.width > 0, size.height > 0 else { return [] }
        let scale = size.width * size.height / CGFloat(bytes.reduce(0, +))
        var areas = bytes.map { CGFloat($0) * scale }[...]
        var bounds = CGRect(origin: .zero, size: size)
        var rects: [CGRect] = []
        while !areas.isEmpty {
            let vertical = bounds.width >= bounds.height
            let side = min(bounds.width, bounds.height)
            guard side > 0 else { break }
            var row = areas.prefix(1)
            while row.count < areas.count {
                let next = areas.prefix(row.count + 1)
                if worst(next, side) > worst(row, side) { break }
                row = next
            }
            let width = row.reduce(0, +) / side
            var cursor = vertical ? bounds.minY : bounds.minX
            for area in row {
                let length = area / width
                rects.append(vertical
                    ? CGRect(x: bounds.minX, y: cursor, width: width, height: length)
                    : CGRect(x: cursor, y: bounds.minY, width: length, height: width))
                cursor += length
            }
            bounds = bounds.divided(atDistance: width, from: vertical ? .minXEdge : .minYEdge).remainder
            areas = areas.dropFirst(row.count)
        }
        return rects
    }

    private static func worst(_ row: ArraySlice<CGFloat>, _ side: CGFloat) -> CGFloat {
        let ratio = row.reduce(0, +) / side
        let square = ratio * ratio
        return max(row.max()! / square, square / row.min()!)
    }
}

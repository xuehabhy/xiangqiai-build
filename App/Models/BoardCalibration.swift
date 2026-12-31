import CoreGraphics
import Foundation

struct BoardCalibration: Codable, Equatable {
    // Normalized positions (0...1 of captured frame) of the outer grid intersections.
    var minX: Double = 0.06
    var minY: Double = 0.25
    var maxX: Double = 0.94
    var maxY: Double = 0.75

    // false = 红方在屏幕下方（常见默认）；true = 黑方在屏幕下方。
    var blackAtBottom: Bool = false

    func sanitized() -> BoardCalibration {
        var c = self
        c.minX = min(max(c.minX, 0.0), c.maxX - 0.2)
        c.minY = min(max(c.minY, 0.0), c.maxY - 0.2)
        c.maxX = max(c.maxX, c.minX + 0.2)
        c.maxY = max(c.maxY, c.minY + 0.2)
        return c
    }

    func point(col: Int, row: Int, in size: CGSize) -> CGPoint {
        let x = (minX + Double(col) / 8.0 * (maxX - minX)) * Double(size.width)
        let y = (minY + Double(row) / 9.0 * (maxY - minY)) * Double(size.height)
        return CGPoint(x: x, y: y)
    }

    func patchRect(col: Int, row: Int, in size: CGSize, fillRatio: CGFloat = 0.92) -> CGRect {
        let gridW = CGFloat(maxX - minX) * size.width
        let gridH = CGFloat(maxY - minY) * size.height
        let cellW = gridW / 8.0
        let cellH = gridH / 9.0
        let side = min(cellW, cellH) * fillRatio
        let center = point(col: col, row: row, in: size)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
            .integral
    }

    func boardRect(in size: CGSize) -> CGRect {
        let tl = point(col: 0, row: 0, in: size)
        let br = point(col: 8, row: 9, in: size)
        return CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
    }
}

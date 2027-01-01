import CoreGraphics
import Foundation
import UIKit

/// Deterministic UIKit renderer for the Picture-in-Picture tactical card.
/// Unlike SwiftUI ImageRenderer (which can produce a blank/black image for offscreen
/// Canvas views on iOS 18), CoreGraphics always produces a visible frame.
enum PiPCardRenderer {
    private static let labels: [Character: String] = [
        "R": "車", "N": "馬", "B": "相", "A": "仕", "K": "帥", "C": "炮", "P": "兵",
        "r": "車", "n": "馬", "b": "象", "a": "士", "k": "將", "c": "砲", "p": "卒"
    ]

    static func image(bestNotation: String,
                      scoreText: String,
                      depthText: String,
                      subLine: String,
                      diagLine1: String = "",
                      diagLine2: String = "",
                      diagLine3: String = "",
                      board: BoardState,
                      segment: MoveSegment?,
                      blackAtBottom: Bool) -> UIImage {
        let scale: CGFloat = 2
        let size = CGSize(width: 480 * scale, height: 300 * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let ctx = UIGraphicsGetCurrentContext()!
            ctx.setFillColor(UIColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))

            // Left: mini board (162 x 264 at 1x)
            let bx: CGFloat = 14 * scale
            let by: CGFloat = 18 * scale
            let bw: CGFloat = 162 * scale
            let bh: CGFloat = 264 * scale
            drawBoard(ctx, rect: CGRect(x: bx, y: by, width: bw, height: bh),
                      board: board, segment: segment, blackAtBottom: blackAtBottom)

            // Right: advice text
            let tx = bx + bw + 14 * scale
            let textWidth = size.width - tx - 14 * scale
            drawText("AI 正招", at: CGPoint(x: tx, y: 20 * scale),
                     font: .boldSystemFont(ofSize: 16 * scale),
                     color: .cyan, maxWidth: textWidth)
            if !depthText.isEmpty {
                drawText(depthText, at: CGPoint(x: tx, y: 22 * scale),
                         font: .systemFont(ofSize: 12 * scale),
                         color: .gray, maxWidth: textWidth, alignRight: true, rightEdge: size.width - 14 * scale)
            }
            drawText(bestNotation.isEmpty ? "分析中…" : bestNotation,
                     at: CGPoint(x: tx, y: 52 * scale),
                     font: .boldSystemFont(ofSize: 42 * scale),
                     color: .white, maxWidth: textWidth)
            drawText(scoreText, at: CGPoint(x: tx, y: 118 * scale),
                     font: .systemFont(ofSize: 15 * scale, weight: .semibold),
                     color: UIColor(red: 0.35, green: 0.95, blue: 0.55, alpha: 1),
                     maxWidth: textWidth)
            drawText(subLine, at: CGPoint(x: tx, y: 150 * scale),
                     font: .systemFont(ofSize: 12 * scale),
                     color: UIColor.white.withAlphaComponent(0.8),
                     maxWidth: textWidth)
            drawText(diagLine1, at: CGPoint(x: tx, y: 176 * scale),
                     font: .systemFont(ofSize: 11 * scale),
                     color: UIColor.yellow.withAlphaComponent(0.92),
                     maxWidth: textWidth)
            drawText(diagLine2, at: CGPoint(x: tx, y: 196 * scale),
                     font: .systemFont(ofSize: 10 * scale),
                     color: UIColor.white.withAlphaComponent(0.65),
                     maxWidth: textWidth)
            drawText(diagLine3, at: CGPoint(x: tx, y: 216 * scale),
                     font: .systemFont(ofSize: 10 * scale),
                     color: UIColor.white.withAlphaComponent(0.65),
                     maxWidth: textWidth)
        }
    }

    private static func drawText(_ text: String,
                                 at point: CGPoint,
                                 font: UIFont,
                                 color: UIColor,
                                 maxWidth: CGFloat,
                                 alignRight: Bool = false,
                                 rightEdge: CGFloat = 0) {
        var size = text.size(withAttributes: [.font: font])
        var fontSize = font.pointSize
        while size.width > maxWidth && fontSize > 9 {
            fontSize -= 1
            let fitted = font.withSize(fontSize)
            size = text.size(withAttributes: [.font: fitted])
        }
        let fittedFont = font.withSize(fontSize)
        let x = alignRight ? rightEdge - size.width : point.x
        text.draw(in: CGRect(x: x, y: point.y, width: max(size.width, 1), height: size.height + 4),
                  withAttributes: [.font: fittedFont, .foregroundColor: color])
    }

    private static func drawBoard(_ ctx: CGContext,
                                  rect: CGRect,
                                  board: BoardState,
                                  segment: MoveSegment?,
                                  blackAtBottom: Bool) {
        ctx.saveGState()
        let wood = UIColor(red: 0.95, green: 0.83, blue: 0.58, alpha: 1).cgColor
        let line = UIColor(red: 0.42, green: 0.25, blue: 0.12, alpha: 1).cgColor
        ctx.setFillColor(wood)
        ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 8).cgPath)
        ctx.fillPath()

        let pad = rect.width * 0.085
        let stepX = (rect.width - pad * 2) / 8
        let stepY = (rect.height - pad * 2) / 9
        let radius = min(stepX, stepY) * 0.42
        func pt(_ col: Int, _ row: Int) -> CGPoint {
            CGPoint(x: rect.minX + pad + CGFloat(col) * stepX,
                    y: rect.minY + pad + CGFloat(row) * stepY)
        }

        ctx.setStrokeColor(line)
        ctx.setLineWidth(1.1)
        for row in 0...9 {
            ctx.move(to: pt(0, row)); ctx.addLine(to: pt(8, row))
        }
        for col in 0...8 {
            ctx.move(to: pt(col, 0)); ctx.addLine(to: pt(col, col == 0 || col == 8 ? 9 : 4))
            if col != 0 && col != 8 {
                ctx.move(to: pt(col, 5)); ctx.addLine(to: pt(col, 9))
            }
        }
        ctx.strokePath()

        ctx.setLineWidth(1.6)
        let border = CGRect(x: rect.minX + pad - 3, y: rect.minY + pad - 3,
                            width: stepX * 8 + 6, height: stepY * 9 + 6)
        ctx.stroke(border)

        for (f1, r1, f2, r2) in [(3, 0, 5, 2), (3, 7, 5, 9)] {
            let v1 = BoardState.logicalToVisual(file: f1, rank: r1, blackAtBottom: blackAtBottom)
            let v2 = BoardState.logicalToVisual(file: f2, rank: r2, blackAtBottom: blackAtBottom)
            ctx.setLineWidth(1)
            ctx.move(to: pt(v1.col, v1.row)); ctx.addLine(to: pt(v2.col, v2.row))
            ctx.move(to: pt(v2.col, v1.row)); ctx.addLine(to: pt(v1.col, v2.row))
            ctx.strokePath()
        }

        if let seg = segment {
            let start = pt(seg.fromCol, seg.fromRow)
            let end = pt(seg.toCol, seg.toRow)
            ctx.setStrokeColor(UIColor(red: 0.05, green: 0.62, blue: 0.28, alpha: 1).cgColor)
            ctx.setLineWidth(4)
            ctx.setLineCap(.round)
            ctx.move(to: start); ctx.addLine(to: end)
            ctx.strokePath()
            let dx = end.x - start.x, dy = end.y - start.y
            let len = max(1, hypot(dx, dy))
            let ux = dx / len, uy = dy / len
            let head = radius * 0.8, wing = radius * 0.45
            ctx.setFillColor(UIColor(red: 0.05, green: 0.62, blue: 0.28, alpha: 1).cgColor)
            ctx.move(to: CGPoint(x: end.x + ux * radius * 0.25, y: end.y + uy * radius * 0.25))
            ctx.addLine(to: CGPoint(x: end.x - ux * head - uy * wing, y: end.y - uy * head + ux * wing))
            ctx.addLine(to: CGPoint(x: end.x - ux * head + uy * wing, y: end.y - uy * head - ux * wing))
            ctx.closePath()
            ctx.fillPath()
        }

        for rank in 0..<10 {
            for file in 0..<9 {
                guard let code = board[file, rank] else { continue }
                let v = BoardState.logicalToVisual(file: file, rank: rank, blackAtBottom: blackAtBottom)
                let center = pt(v.col, v.row)
                let pr = CGRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2)
                let isRed = code.uppercased() == code
                let ink = isRed
                    ? UIColor(red: 0.80, green: 0.12, blue: 0.10, alpha: 1)
                    : UIColor(red: 0.14, green: 0.14, blue: 0.16, alpha: 1)
                ctx.setFillColor(UIColor(red: 1, green: 0.96, blue: 0.86, alpha: 1).cgColor)
                ctx.fillEllipse(in: pr)
                ctx.setStrokeColor(ink.cgColor)
                ctx.setLineWidth(max(1.2, radius * 0.1))
                ctx.strokeEllipse(in: pr)

                let label = labels[code.first ?? "C"] ?? "?"
                let font = UIFont.boldSystemFont(ofSize: radius * 1.05)
                let ts = label.size(withAttributes: [.font: font])
                label.draw(at: CGPoint(x: center.x - ts.width / 2, y: center.y - ts.height / 2),
                           withAttributes: [.font: font, .foregroundColor: ink])
            }
        }
        ctx.restoreGState()
    }
}

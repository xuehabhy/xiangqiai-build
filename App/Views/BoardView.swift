import SwiftUI

struct BoardView: View {
    let board: BoardState
    var blackAtBottom: Bool = false
    var bestSegment: MoveSegment? = nil
    var uncertainIndices: Set<Int> = []
    var selectedLogicalIndex: Int? = nil
    var onSquareTap: ((Int) -> Void)? = nil

    static let pieceLabels: [Character: String] = [
        "R": "車", "N": "馬", "B": "相", "A": "仕", "K": "帥", "C": "炮", "P": "兵",
        "r": "車", "n": "馬", "b": "象", "a": "士", "k": "將", "c": "砲", "p": "卒"
    ]

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let pad: CGFloat = 14
            let stepX = (width - pad * 2) / 8
            let stepY = (height - pad * 2) / 9
            let radius = min(stepX, stepY) * 0.42

            Canvas { ctx, _ in
                let bgRect = CGRect(x: 0, y: 0, width: width, height: height)
                ctx.fill(Path(roundedRect: bgRect, cornerRadius: 12),
                         with: .color(Color(red: 0.95, green: 0.83, blue: 0.58)))

                let woodLine = Color(red: 0.42, green: 0.25, blue: 0.12)

                func pt(_ col: Int, _ row: Int) -> CGPoint {
                    CGPoint(x: pad + CGFloat(col) * stepX, y: pad + CGFloat(row) * stepY)
                }

                // Horizontal lines
                for row in 0...9 {
                    var path = Path()
                    path.move(to: pt(0, row))
                    path.addLine(to: pt(8, row))
                    ctx.stroke(path, with: .color(woodLine), lineWidth: 1.3)
                }
                // Vertical lines (with river gap except sides)
                for col in 0...8 {
                    var path = Path()
                    if col == 0 || col == 8 {
                        path.move(to: pt(col, 0))
                        path.addLine(to: pt(col, 9))
                    } else {
                        path.move(to: pt(col, 0))
                        path.addLine(to: pt(col, 4))
                        path.move(to: pt(col, 5))
                        path.addLine(to: pt(col, 9))
                    }
                    ctx.stroke(path, with: .color(woodLine), lineWidth: 1.3)
                }
                var border = Path()
                border.addRect(CGRect(x: pad - 4, y: pad - 4, width: stepX * 8 + 8, height: stepY * 9 + 8))
                ctx.stroke(border, with: .color(woodLine), lineWidth: 2.2)

                // Palaces in logical coordinates
                let palaces: [(Int, Int, Int, Int)] = [(3, 0, 5, 2), (3, 7, 5, 9)]
                for (f1, r1, f2, r2) in palaces {
                    let v1 = BoardState.logicalToVisual(file: f1, rank: r1, blackAtBottom: blackAtBottom)
                    let v2 = BoardState.logicalToVisual(file: f2, rank: r2, blackAtBottom: blackAtBottom)
                    var diag = Path()
                    diag.move(to: pt(v1.col, v1.row)); diag.addLine(to: pt(v2.col, v2.row))
                    diag.move(to: pt(v2.col, v1.row)); diag.addLine(to: pt(v1.col, v2.row))
                    ctx.stroke(diag, with: .color(woodLine), lineWidth: 1.2)
                }

                // River label
                let riverY = pad + stepY * 4.5
                let riverText = ctx.resolve(Text("楚河  ·  漢界")
                    .font(.system(size: min(stepX * 0.45, 20), weight: .bold, design: .serif))
                    .foregroundColor(Color(red: 0.55, green: 0.34, blue: 0.18)))
                ctx.draw(riverText, at: CGPoint(x: width / 2, y: riverY))

                // Uncertain highlights
                for index in uncertainIndices {
                    let f = index % 9, r = index / 9
                    let v = BoardState.logicalToVisual(file: f, rank: r, blackAtBottom: blackAtBottom)
                    let rect = CGRect(x: pt(v.col, v.row).x - radius, y: pt(v.col, v.row).y - radius,
                                      width: radius * 2, height: radius * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.orange.opacity(0.6)))
                }

                // Best move arrow
                if let seg = bestSegment {
                    let start = pt(seg.fromCol, seg.fromRow)
                    let end = pt(seg.toCol, seg.toRow)
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: end)
                    let arrowColor = Color(red: 0.05, green: 0.62, blue: 0.28)
                    ctx.stroke(line, with: .color(arrowColor), style: StrokeStyle(lineWidth: 5, lineCap: .round))

                    let dx = end.x - start.x, dy = end.y - start.y
                    let len = max(1, hypot(dx, dy))
                    let ux = dx / len, uy = dy / len
                    let headLen = radius * 0.85
                    let wing = radius * 0.48
                    var head = Path()
                    head.move(to: CGPoint(x: end.x + ux * radius * 0.3, y: end.y + uy * radius * 0.3))
                    head.addLine(to: CGPoint(x: end.x - ux * headLen - uy * wing, y: end.y - uy * headLen + ux * wing))
                    head.addLine(to: CGPoint(x: end.x - ux * headLen + uy * wing, y: end.y - uy * headLen - ux * wing))
                    head.closeSubpath()
                    ctx.fill(head, with: .color(arrowColor))
                }

                // Pieces
                for rank in 0..<10 {
                    for file in 0..<9 {
                        guard let code = board[file, rank] else { continue }
                        let v = BoardState.logicalToVisual(file: file, rank: rank, blackAtBottom: blackAtBottom)
                        let center = pt(v.col, v.row)
                        let pieceRect = CGRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2)
                        let isRed = code.uppercased() == code
                        let ink = isRed ? Color(red: 0.80, green: 0.12, blue: 0.10) : Color(red: 0.14, green: 0.14, blue: 0.16)

                        ctx.fill(Path(ellipseIn: pieceRect), with: .color(Color(red: 1, green: 0.96, blue: 0.86)))
                        ctx.stroke(Path(ellipseIn: pieceRect), with: .color(ink), lineWidth: max(2, radius * 0.1))
                        let inner = pieceRect.insetBy(dx: radius * 0.16, dy: radius * 0.16)
                        ctx.stroke(Path(ellipseIn: inner), with: .color(ink.opacity(0.65)), lineWidth: 1)

                        let label = Self.pieceLabels[code.first ?? "C"] ?? "?"
                        let pieceText = ctx.resolve(Text(label)
                            .font(.system(size: radius * 1.08, weight: .bold, design: .serif))
                            .foregroundColor(ink))
                        ctx.draw(pieceText, at: center)
                    }
                }

                // Selected square ring
                if let selected = selectedLogicalIndex {
                    let f = selected % 9, r = selected / 9
                    let v = BoardState.logicalToVisual(file: f, rank: r, blackAtBottom: blackAtBottom)
                    let rect = CGRect(x: pt(v.col, v.row).x - radius - 3, y: pt(v.col, v.row).y - radius - 3,
                                      width: (radius + 3) * 2, height: (radius + 3) * 2)
                    ctx.stroke(Path(ellipseIn: rect), with: .color(.blue), style: StrokeStyle(lineWidth: 3, dash: [5, 3]))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let onSquareTap else { return }
                let col = Int(((location.x - pad) / stepX).rounded())
                let row = Int(((location.y - pad) / stepY).rounded())
                guard (0...8).contains(col), (0...9).contains(row) else { return }
                let logical = BoardState.visualToLogical(col: col, row: row, blackAtBottom: blackAtBottom)
                onSquareTap(logical.rank * 9 + logical.file)
            }
        }
        .aspectRatio(8.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

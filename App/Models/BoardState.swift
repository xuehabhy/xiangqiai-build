import Foundation

enum Side: String, Codable, CaseIterable {
    case red
    case black

    var label: String { self == .red ? "红方" : "黑方" }
    var toggled: Side { self == .red ? .black : .red }
}

struct MoveSegment: Equatable {
    let fromCol: Int
    let fromRow: Int
    let toCol: Int
    let toRow: Int
}

struct CandidateLine: Identifiable, Equatable {
    let id = UUID()
    let uciMove: String
    let notation: String
    let scoreText: String
    let depth: Int
    let pv: String
}

struct BoardState: Equatable {
    static let startFEN = "rnbakabnr/9/1c5c1/p1p1p1p1p/9/9/P1P1P1P1P/1C5C1/9/RNBAKABNR w - - 0 1"
    static let pieceChars: Set<Character> = Set("RNBAKCP rnbakcp".filter { $0 != " " })

    // squares[rank * 9 + file], rank 0 = 红方底线, rank 9 = 黑方底线, file 0 = 'a'.
    var squares: [String?]

    init(squares: [String?]? = nil) {
        if let squares, squares.count == 90 {
            self.squares = squares
        } else {
            self.squares = Array(repeating: nil, count: 90)
        }
    }

    static func start() -> BoardState {
        fromFEN(startFEN) ?? BoardState()
    }

    static func fromFEN(_ fen: String) -> BoardState? {
        guard let placement = fen.split(separator: " ").first else { return nil }
        let rows = placement.split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 10 else { return nil }

        var board = BoardState()
        for (rowIndex, row) in rows.enumerated() {
            let rank = 9 - rowIndex
            var file = 0
            for ch in row {
                if let skip = ch.wholeNumberValue {
                    guard skip >= 1 else { return nil }
                    file += skip
                } else if pieceChars.contains(ch) {
                    guard file < 9 else { return nil }
                    board.setPiece(String(ch), file: file, rank: rank)
                    file += 1
                } else {
                    return nil
                }
            }
            guard file == 9 else { return nil }
        }
        return board
    }

    func placementFEN() -> String {
        var rows: [String] = []
        for rank in stride(from: 9, through: 0, by: -1) {
            var row = ""
            var empty = 0
            for file in 0..<9 {
                if let code = self[file, rank] {
                    if empty > 0 { row += String(empty); empty = 0 }
                    row += code
                } else {
                    empty += 1
                }
            }
            if empty > 0 { row += String(empty) }
            rows.append(row)
        }
        return rows.joined(separator: "/")
    }

    func fen(side: Side) -> String {
        "\(placementFEN()) \(side == .red ? "w" : "b") - - 0 1"
    }

    subscript(file: Int, rank: Int) -> String? {
        get {
            guard (0..<9).contains(file), (0..<10).contains(rank) else { return nil }
            return squares[rank * 9 + file]
        }
        set {
            guard (0..<9).contains(file), (0..<10).contains(rank) else { return }
            squares[rank * 9 + file] = newValue
        }
    }

    func isEmptyBoard() -> Bool {
        squares.allSatisfy { $0 == nil }
    }

    // MARK: - Coordinate conversion

    static func uciSquare(file: Int, rank: Int) -> String {
        let scalar = UnicodeScalar(UInt8(97 + file))
        return "\(Character(scalar))\(rank)"
    }

    static func parseUciSquare(_ token: String) -> (file: Int, rank: Int)? {
        let chars = Array(token)
        guard chars.count == 2, let scalar = chars[0].unicodeScalars.first else { return nil }
        let file = Int(scalar.value) - 97
        guard (0..<9).contains(file), let rank = Int(String(chars[1])), (0..<10).contains(rank) else {
            return nil
        }
        return (file, rank)
    }

    static func logicalToVisual(file: Int, rank: Int, blackAtBottom: Bool) -> (col: Int, row: Int) {
        let col = blackAtBottom ? 8 - file : file
        let row = blackAtBottom ? rank : 9 - rank
        return (col, row)
    }

    static func visualToLogical(col: Int, row: Int, blackAtBottom: Bool) -> (file: Int, rank: Int) {
        let file = blackAtBottom ? 8 - col : col
        let rank = blackAtBottom ? row : 9 - row
        return (file, rank)
    }

    func visualMove(forUci uci: String, blackAtBottom: Bool) -> MoveSegment? {
        let s = uci.prefix(4)
        guard s.count == 4,
              let from = BoardState.parseUciSquare(String(s.prefix(2))),
              let to = BoardState.parseUciSquare(String(s.suffix(2))) else { return nil }
        let fFrom = BoardState.logicalToVisual(file: from.file, rank: from.rank, blackAtBottom: blackAtBottom)
        let fTo = BoardState.logicalToVisual(file: to.file, rank: to.rank, blackAtBottom: blackAtBottom)
        return MoveSegment(fromCol: fFrom.col, fromRow: fFrom.row, toCol: fTo.col, toRow: fTo.row)
    }

    func applying(uci: String) -> BoardState {
        var copy = self
        guard uci.count >= 4,
              let from = BoardState.parseUciSquare(String(uci.prefix(2))) else { return copy }
        let rest = uci.dropFirst(2).prefix(2)
        guard let to = BoardState.parseUciSquare(String(rest)) else { return copy }
        let piece = copy[from.file, from.rank]
        copy[from.file, from.rank] = nil
        copy[to.file, to.rank] = piece
        return copy
    }

    // MARK: - Chinese notation

    static let redFiles = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    func notation(forUci uci: String) -> String {
        guard uci.count >= 4,
              let from = BoardState.parseUciSquare(String(uci.prefix(2))),
              let to = BoardState.parseUciSquare(String(uci.dropFirst(2).prefix(2))),
              let code = self[from.file, from.rank] else {
            return uci
        }

        let kind = code.uppercased().first ?? "C"
        let isRed = code.uppercased() == code
        let redNames: [Character: String] = ["R": "车", "N": "马", "B": "相", "A": "仕", "K": "帅", "C": "炮", "P": "兵"]
        let blackNames: [Character: String] = ["R": "车", "N": "马", "B": "象", "A": "士", "K": "将", "C": "炮", "P": "卒"]
        let name = (isRed ? redNames[kind] : blackNames[kind]) ?? ""

        func fileStr(_ file: Int) -> String {
            let n = isRed ? (9 - file) : (file + 1)
            return isRed ? BoardState.redFiles[max(0, min(9, n))] : String(n)
        }

        if from.rank == to.rank {
            return "\(name)\(fileStr(from.file))平\(fileStr(to.file))"
        }

        let isForward = isRed ? (to.rank > from.rank) : (to.rank < from.rank)
        let verb = isForward ? "进" : "退"
        if kind == "N" || kind == "B" || kind == "A" {
            return "\(name)\(fileStr(from.file))\(verb)\(fileStr(to.file))"
        } else {
            let steps = abs(to.rank - from.rank)
            let stepStr = isRed ? BoardState.redFiles[max(1, min(9, steps))] : String(steps)
            return "\(name)\(fileStr(from.file))\(verb)\(stepStr)"
        }
    }

    func speechText(forUci uci: String) -> String {
        let digits = ["0": "零", "1": "一", "2": "二", "3": "三", "4": "四",
                      "5": "五", "6": "六", "7": "七", "8": "八", "9": "九"]
        var text = notation(forUci: uci)
        for (k, v) in digits { text = text.replacingOccurrences(of: k, with: v) }
        return text
    }

    func pvNotation(pv: String, maxPlies: Int = 4) -> String {
        var current = self
        var parts: [String] = []
        for move in pv.split(separator: " ").prefix(maxPlies).map(String.init) {
            parts.append(current.notation(forUci: move))
            current = current.applying(uci: move)
        }
        return parts.joined(separator: " ")
    }

    func validationWarnings() -> [String] {
        var redKings = 0, blackKings = 0
        for code in squares.compactMap({ $0 }) {
            if code == "K" { redKings += 1 }
            if code == "k" { blackKings += 1 }
        }
        var warnings: [String] = []
        if redKings != 1 { warnings.append("红帅/将数量异常(\(redKings))") }
        if blackKings != 1 { warnings.append("黑将数量异常(\(blackKings))") }
        return warnings
    }

    // Score formatting from Red's perspective
    static func scoreText(cp: Int, isMate: Bool, mateMoves: Int) -> String {
        if isMate {
            return mateMoves >= 0 ? "红方杀棋(\(mateMoves)步)" : "红方被绝杀(\(-mateMoves)步)"
        }
        let sign = cp >= 0 ? "+" : ""
        return "\(sign)\(cp)（红方视角）"
    }
}

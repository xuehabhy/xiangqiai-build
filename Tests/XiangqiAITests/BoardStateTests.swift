import XCTest
@testable import XiangqiAI

final class BoardStateTests: XCTestCase {
    func testInitialFENRoundTrip() {
        let board = BoardState.start()
        XCTAssertEqual(board.placementFEN(), "rnbakabnr/9/1c5c1/p1p1p1p1p/9/9/P1P1P1P1P/1C5C1/9/RNBAKABNR")
        XCTAssertEqual(board.fen(side: .red), BoardState.startFEN)
    }

    func testVisualLogicalCoordinateConversion() {
        // File b (1), rank 2 with red at bottom -> col 1, row 7
        let v1 = BoardState.logicalToVisual(file: 1, rank: 2, blackAtBottom: false)
        XCTAssertEqual(v1.col, 1)
        XCTAssertEqual(v1.row, 7)

        // With black at bottom -> horizontally mirrored and vertically mirrored
        let v2 = BoardState.logicalToVisual(file: 1, rank: 2, blackAtBottom: true)
        XCTAssertEqual(v2.col, 7)
        XCTAssertEqual(v2.row, 2)

        for flipped in [false, true] {
            for col in 0..<9 {
                for row in 0..<10 {
                    let l = BoardState.visualToLogical(col: col, row: row, blackAtBottom: flipped)
                    let back = BoardState.logicalToVisual(file: l.file, rank: l.rank, blackAtBottom: flipped)
                    XCTAssertEqual(back.col, col)
                    XCTAssertEqual(back.row, row)
                }
            }
        }
    }

    func testChineseNotationAndSpeech() {
        let board = BoardState.start()
        // h2 -> e2 is Red cannon on h file (2nd from red's right) moving to file 5 (中)
        XCTAssertEqual(board.notation(forUci: "h2e2"), "炮二平五")
        XCTAssertEqual(board.notation(forUci: "b2e2"), "炮八平五")
        // Red horse b0 -> c2: diagonal knight uses destination file number (c = 7 for red)
        XCTAssertEqual(board.notation(forUci: "b0c2"), "马八进七")
        // Black horse b9 -> c7: b = black file 2, target c = black file 3
        XCTAssertEqual(board.notation(forUci: "b9c7"), "马2进3")
    }

    func testMoveSegmentAndApplying() {
        let board = BoardState.start()
        let seg = board.visualMove(forUci: "h2e2", blackAtBottom: false)
        XCTAssertEqual(seg?.fromCol, 7)
        XCTAssertEqual(seg?.fromRow, 7)
        XCTAssertEqual(seg?.toCol, 4)
        XCTAssertEqual(seg?.toRow, 7)

        let after = board.applying(uci: "h2e2")
        XCTAssertNil(after[7, 2])
        XCTAssertEqual(after[4, 2], "C")
        XCTAssertEqual(after.validationWarnings(), [])
    }
}

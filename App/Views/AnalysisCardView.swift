import SwiftUI

/// Rendered both on-screen and into the floating Picture-in-Picture window.
struct PiPCardView: View {
    let bestNotation: String
    let scoreText: String
    let depthText: String
    let subLine: String
    let board: BoardState
    let segment: MoveSegment?
    var blackAtBottom: Bool = false

    var body: some View {
        HStack(spacing: 18) {
            BoardView(board: board, blackAtBottom: blackAtBottom, bestSegment: segment)
                .frame(width: 250, height: 410)

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("AI 正招")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.cyan)
                    Spacer()
                    Text(depthText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.gray)
                }

                Text(bestNotation)
                    .font(.system(size: 68, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Text(scoreText)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(Color(red: 0.35, green: 0.95, blue: 0.55))
                    .lineLimit(2)

                Text(subLine)
                    .font(.system(size: 20))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(3)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 720, height: 440)
        .background(Color(red: 0.09, green: 0.10, blue: 0.12))
    }
}

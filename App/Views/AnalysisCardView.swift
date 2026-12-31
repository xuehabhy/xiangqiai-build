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
        HStack(spacing: 12) {
            BoardView(board: board, blackAtBottom: blackAtBottom, bestSegment: segment)
                .frame(width: 162, height: 264)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("AI 正招")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.cyan)
                    Spacer()
                    Text(depthText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.gray)
                }

                Text(bestNotation)
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Text(scoreText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(red: 0.35, green: 0.95, blue: 0.55))
                    .lineLimit(2)

                Text(subLine)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(2)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(width: 480, height: 300)
        .background(Color(red: 0.09, green: 0.10, blue: 0.12))
    }
}

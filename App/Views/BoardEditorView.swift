import SwiftUI
import UIKit

struct BoardEditorView: View {
    @EnvironmentObject var model: AppViewModel
    @State private var fenText = BoardState.startFEN

    private let redPieces: [(String, String)] = [
        ("帥", "K"), ("仕", "A"), ("相", "B"), ("馬", "N"), ("車", "R"), ("炮", "C"), ("兵", "P")
    ]
    private let blackPieces: [(String, String)] = [
        ("將", "k"), ("士", "a"), ("象", "b"), ("馬", "n"), ("車", "r"), ("砲", "c"), ("卒", "p")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("点击棋盘上的格子，再点下方对应棋子即可修改。橙色圆圈表示机器拿不准的位置。")
                            .font(.subheadline)
                        Text("如果来自屏幕识别，你的修改会自动学习当前象棋 App 的棋子皮肤模板（已学习 \(model.templateCount) 个样本）。")
                            .font(.caption)
                            .foregroundColor(.blue)
                        if let idx = model.selectedSquare {
                            let f = idx % 9, r = idx / 9
                            Text("当前选中：第 \(f + 1) 路（逻辑 file \(f)），rank \(r)，当前棋子 \(model.board[f, r] ?? "空")")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))

                    BoardView(
                        board: model.board,
                        blackAtBottom: model.calibration.blackAtBottom,
                        bestSegment: model.bestSegment,
                        uncertainIndices: model.uncertainIndices,
                        selectedLogicalIndex: model.selectedSquare,
                        onSquareTap: { index in model.selectedSquare = index }
                    )
                    .frame(maxHeight: 440)

                    paletteSection(title: "红方棋子", items: redPieces, color: .red)
                    paletteSection(title: "黑方棋子", items: blackPieces, color: .primary)

                    HStack(spacing: 10) {
                        Button("橡皮擦（置空）") {
                            model.applyEditToSelectedSquare(pieceCode: nil)
                        }
                        .buttonStyle(.bordered)
                        Button("初始局面") {
                            model.resetToStart()
                        }
                        .buttonStyle(.bordered)
                        Button("全部清空") {
                            model.clearManualBoard()
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.subheadline)

                    HStack {
                        Toggle("黑方在屏幕下方视角", isOn: $model.calibration.blackAtBottom)
                        Spacer()
                    }
                    .font(.caption)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("高级测试：FEN 导入").font(.headline)
                        TextField("粘贴 FEN", text: $fenText)
                            .font(.system(.caption, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        HStack {
                            Button("载入 FEN") {
                                if !model.loadFEN(fenText) {
                                    model.statusMessage = "FEN 格式不正确：需要 10 行、每行合计 9 个位置。"
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("复制当前 FEN") {
                                UIPasteboard.general.string = model.board.fen(side: model.sideToMove)
                                fenText = model.board.fen(side: model.sideToMove)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))

                    Button("清空已学习的棋子模板", role: .destructive) {
                        model.clearTemplates()
                    }
                    .font(.footnote)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("棋盘校对与模板训练")
        }
    }

    private func paletteSection(title: String, items: [(String, String)], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundColor(color)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 8) {
                ForEach(items, id: \.1) { pair in
                    Button {
                        model.applyEditToSelectedSquare(pieceCode: pair.1)
                    } label: {
                        Text(pair.0)
                            .font(.title3.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemGroupedBackground)))
                            .foregroundColor(color)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
    }
}

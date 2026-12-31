import Foundation

@MainActor
final class EngineController: ObservableObject {
    @Published private(set) var candidates: [CandidateLine] = []
    @Published private(set) var bestUci: String = ""
    @Published private(set) var bestNotation: String = ""
    @Published private(set) var bestPvText: String = ""
    @Published private(set) var scoreText: String = "尚未分析"
    @Published private(set) var isThinking: Bool = false
    @Published private(set) var engineStatus: String = "引擎尚未加载"
    @Published private(set) var engineReady: Bool = false

    private var bridge: PikafishBridge?
    private var generation: Int = 0
    private var analysisBoard: BoardState = .start()

    func prepareEngine(threads: Int = 2, hashMB: Int = 128) {
        guard bridge == nil else { return }
        guard let nnueURL = Bundle.main.url(forResource: "pikafish", withExtension: "nnue") else {
            engineStatus = "缺少 pikafish.nnue（请在 Mac 运行 Scripts/setup.sh 自动下载并编译）"
            return
        }

        var nsError: NSError?
        let bridge: PikafishBridge?
        do {
            // ObjC `error:` tail parameter imports into Swift as a throwing initializer.
            bridge = try PikafishBridge(nnuePath: nnueURL.path, threads: threads, hashMB: hashMB)
        } catch {
            bridge = nil
            nsError = error as NSError
        }
        if let bridge {
            self.bridge = bridge
            engineReady = true
            engineStatus = "皮卡鱼已就绪（离线本地计算，NNUE 已加载）"
        } else {
            engineStatus = nsError?.localizedDescription ?? "引擎初始化失败"
        }
    }

    func analyze(board: BoardState,
                 side: Side,
                 movetimeMs: Int,
                 multiPV: Int = 3,
                 onBest: ((CandidateLine?) -> Void)? = nil) {
        prepareEngine()
        guard let bridge else {
            onBest?(nil)
            return
        }

        generation += 1
        let gen = generation
        analysisBoard = board
        isThinking = true
        engineStatus = "皮卡鱼思考中…（\(movetimeMs)ms，MultiPV \(multiPV)）"

        bridge.analyzeFEN(board.fen(side: side),
                         movetimeMs: movetimeMs,
                         multiPV: multiPV,
                         generation: gen) { [weak self] rawCandidates, bestMove, returnedGen, errorMessage in
            Task { @MainActor in
                guard let self, returnedGen == self.generation else { return }
                self.isThinking = false

                if let errorMessage, !errorMessage.isEmpty {
                    self.engineStatus = "局面分析失败：\(errorMessage)"
                    onBest?(nil)
                    return
                }

                let boardSnapshot = self.analysisBoard
                var lines: [CandidateLine] = []
                for item in rawCandidates {
                    let uci = item.uciMove.isEmpty ? bestMove : item.uciMove
                    let scoreText = BoardState.scoreText(cp: Int(item.scoreCP),
                                                         isMate: item.isMate,
                                                         mateMoves: Int(item.mateMoves))
                    lines.append(CandidateLine(
                        uciMove: uci,
                        notation: boardSnapshot.notation(forUci: uci),
                        scoreText: scoreText,
                        depth: Int(item.depth),
                        pv: boardSnapshot.pvNotation(pv: item.pv, maxPlies: 4)
                    ))
                }

                let resolvedBest = bestMove.isEmpty ? (lines.first?.uciMove ?? "") : bestMove
                self.candidates = lines
                self.bestUci = resolvedBest
                self.bestNotation = boardSnapshot.notation(forUci: resolvedBest)
                if let top = lines.first(where: { $0.uciMove == resolvedBest }) ?? lines.first {
                    self.bestPvText = top.pv
                    self.scoreText = top.scoreText
                    self.engineStatus = "深度 \(top.depth) · 最佳走法 \(resolvedBest)"
                    onBest?(CandidateLine(uciMove: resolvedBest,
                                          notation: self.bestNotation,
                                          scoreText: self.scoreText,
                                          depth: top.depth,
                                          pv: top.pv))
                } else {
                    self.bestPvText = ""
                    self.scoreText = "-"
                    self.engineStatus = "没有可用走法（可能绝杀/困毙）"
                    onBest?(nil)
                }
            }
        }
    }

    func cancel() {
        generation += 1
        bridge?.cancel()
        isThinking = false
    }
}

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
    @Published private(set) var engineSelfTestText: String = "引擎自检未运行"
    @Published private(set) var analysisSerial: Int = 0

    private var bridge: PikafishBridge?
    private var generation: Int = 0
    private var analysisBoard: BoardState = .start()
    private var watchdogItem: DispatchWorkItem?
    private var pendingOnBest: ((CandidateLine?) -> Void)?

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
            isThinking = false
            scoreText = "-"
            engineStatus = "引擎未就绪（缺少权重或初始化失败）"
            onBest?(nil)
            return
        }

        watchdogItem?.cancel()
        watchdogItem = nil
        pendingOnBest = nil
        // Stop any previous search so the serial engine queue frees up immediately.
        // cancel() no longer mutates generations, so results are never orphaned.
        bridge.cancel()

        generation += 1
        analysisSerial += 1
        let gen = generation
        analysisBoard = board
        isThinking = true
        scoreText = "计算中…"
        engineStatus = "皮卡鱼思考中…（\(movetimeMs)ms，MultiPV \(multiPV)）"
        pendingOnBest = onBest

        // Watchdog is a last-resort safety net only (EngineCore caps at movetime+4s).
        let timeoutSec = Double(movetimeMs) / 1000.0 + 20.0
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen, self.isThinking else { return }
                self.isThinking = false
                self.scoreText = "分析超时"
                self.engineStatus = "分析超时已自动复位，准备重新计算"
                let cb = self.pendingOnBest
                self.pendingOnBest = nil
                cb?(nil)
            }
        }
        watchdogItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSec, execute: work)

        bridge.analyzeFEN(board.fen(side: side),
                         movetimeMs: movetimeMs,
                         multiPV: multiPV,
                         generation: gen) { [weak self] rawCandidates, bestMove, returnedGen, errorMessage in
            Task { @MainActor in
                guard let self else { return }
                let isCurrent = returnedGen == self.generation
                guard isCurrent || self.isThinking else {
                    // A genuinely stale result and nothing is waiting: ignore it.
                    return
                }
                if isCurrent {
                    self.watchdogItem?.cancel()
                    self.watchdogItem = nil
                    self.isThinking = false
                }
                let cb = isCurrent ? self.pendingOnBest : nil
                if isCurrent { self.pendingOnBest = nil }

                if let errorMessage, !errorMessage.isEmpty {
                    if isCurrent {
                        self.scoreText = "无效局面"
                        self.engineStatus = "局面分析失败：\(errorMessage)"
                    }
                    cb?(nil)
                    return
                }
                guard !rawCandidates.isEmpty || !bestMove.isEmpty else {
                    // No line at all: keep UI honest instead of an endless "计算中…".
                    if isCurrent {
                        self.scoreText = "无结果"
                        self.engineStatus = "引擎未返回走法，等待重新计算"
                    }
                    cb?(nil)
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
                // Even a stale-but-valid line is shown as a reference move, so the
                // floating card never sits on "计算中…" while recognition jitters.
                self.candidates = lines
                self.bestUci = resolvedBest
                self.bestNotation = resolvedBest.isEmpty ? "无可用招" : boardSnapshot.notation(forUci: resolvedBest)
                if let top = lines.first(where: { $0.uciMove == resolvedBest }) ?? lines.first {
                    self.bestPvText = top.pv
                    self.scoreText = top.scoreText
                    self.engineStatus = isCurrent
                        ? "深度 \(top.depth) · 最佳走法 \(resolvedBest)"
                        : "参考招 · 深度 \(top.depth)（识别更新中）"
                    cb?(CandidateLine(uciMove: resolvedBest,
                                      notation: self.bestNotation,
                                      scoreText: self.scoreText,
                                      depth: top.depth,
                                      pv: top.pv))
                } else if isCurrent {
                    self.bestPvText = ""
                    self.scoreText = "-"
                    self.engineStatus = "没有可用走法（可能绝杀/困毙）"
                    cb?(nil)
                }
            }
        }
    }

    /// Verifies the whole Pikafish chain on the device with a known legal opening FEN.
    /// The result is shown on the floating card, so a broken engine is visible immediately.
    func runEngineSelfTest() {
        engineSelfTestText = "引擎自检中…"
        prepareEngine()
        guard let bridge else {
            engineSelfTestText = "引擎自检✗ 未初始化"
            return
        }
        let start = Date()
        let fen = BoardState.startFEN
        bridge.analyzeFEN(fen, movetimeMs: 600, multiPV: 1, generation: 900_000) {
            [weak self] items, bestMove, _, errorMessage in
            Task { @MainActor in
                guard let self else { return }
                let secs = Date().timeIntervalSince(start)
                if let errorMessage, !errorMessage.isEmpty {
                    self.engineSelfTestText = String(format: "引擎自检✗ %.1fs 错误", secs)
                } else if !bestMove.isEmpty || !items.isEmpty {
                    let bm = bestMove.isEmpty ? (items.first?.uciMove ?? "") : bestMove
                    self.engineSelfTestText = String(format: "引擎自检✓ %@ 深%d %.1fs",
                                                     bm, items.first?.depth ?? 0, secs)
                } else {
                    self.engineSelfTestText = String(format: "引擎自检✗ %.1fs 无结果", secs)
                }
            }
        }
    }

    func reportIdleStatus(_ text: String) {
        isThinking = false
        engineStatus = text
    }

    func cancel() {
        generation += 1
        watchdogItem?.cancel()
        watchdogItem = nil
        pendingOnBest = nil
        bridge?.cancel()
        isThinking = false
        scoreText = "尚未分析"
        bestUci = ""
        bestNotation = ""
        candidates = []
    }
}

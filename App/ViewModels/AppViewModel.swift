import Combine
import CoreGraphics
import Foundation
import ReplayKit
import SwiftUI
import UIKit

@MainActor
final class AppViewModel: ObservableObject {
    @Published var board: BoardState = .start()
    @Published var sideToMove: Side = .red
    @Published var uncertainIndices: Set<Int> = []

    @Published var statusMessage: String = "准备就绪。开启读屏后会自动识别棋盘，无需手动校准。"
    @Published var recognitionInfo: String = ""
    @Published var autoCalibrationEnabled: Bool = true {
        didSet { UserDefaults.standard.set(autoCalibrationEnabled, forKey: Self.autoCalibrationKey) }
    }
    @Published var autoCalibrationStatus: String = "自动校准已开启（首次收到画面即自动对齐棋盘与朝向）"
    @Published var isLiveCapturing: Bool = false
    @Published var isReplayKitActive: Bool = false
    @Published var replayKitStatus: String = "未开启。适合 iOS 18～26：通过系统屏幕广播后台自动分析并语音报招。"
    @Published var lastScreenshot: UIImage?

    @Published var calibration: BoardCalibration = BoardCalibration() {
        didSet {
            let clean = calibration.sanitized()
            if clean != calibration {
                calibration = clean
                return
            }
            lastAutoLearnedCalibrationKey = ""
            if let data = try? JSONEncoder().encode(clean) {
                UserDefaults.standard.set(data, forKey: Self.calibrationDefaultsKey)
            }
        }
    }

    // Settings
    @Published var autoAnalyze: Bool = true
    @Published var voiceEnabled: Bool = false
    @Published var notificationEnabled: Bool = true
    @Published var movetimeMs: Double = 800

    // Manual board editor
    @Published var selectedSquare: Int? = nil

    let engine = EngineController()
    let speaker = AdviceSpeaker()
    let pip = PictureInPicturePresenter()

    private static let calibrationDefaultsKey = "xiangqi.boardCalibration.v1"
    private static let autoCalibrationKey = "xiangqi.autoCalibration.v1"
    private let worker = RecognitionWorker()

    private var latestCGImage: CGImage?
    private var latestFeatures: [Int: [Float]] = [:]
    private var lastCandidatePlacement = ""
    private var stableCount = 0
    private var lastConfirmedPlacement = ""
    private var lastAnalyzedPlacement = ""
    private var lastAnalysisStart = Date.distantPast
    private var lastMeanScore: Double = 0
    private var lastImageSizeText = ""
    private var lastUsedCalText = ""
    private var lastSelfTestText = ""
    private var voteWindow: [[String?]] = []
    private let voteWindowSize = 5
    private var diagnosticsTimer: Timer?
    private var forcedRetryCount = 0
    private let voteKinds = ["K", "R", "N", "B", "A", "C", "P",
                            "k", "r", "n", "b", "a", "c", "p"]
    private var lastAutoLearnedCalibrationKey = ""
    private var cancellables = Set<AnyCancellable>()
    private var screenCaptureObject: AnyObject?
    private let replayReceiver = ReplayKitReceiver()
    private let audioKeeper = BackgroundAudioKeeper()
    private var hasReceivedReplayFrame = false
    private var broadcastPicker: RPSystemBroadcastPickerView?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.calibrationDefaultsKey),
           let decoded = try? JSONDecoder().decode(BoardCalibration.self, from: data) {
            calibration = decoded
        }
        if UserDefaults.standard.object(forKey: Self.autoCalibrationKey) != nil {
            autoCalibrationEnabled = UserDefaults.standard.bool(forKey: Self.autoCalibrationKey)
        }
        board = .start()
        lastCandidatePlacement = board.placementFEN()
        lastConfirmedPlacement = lastCandidatePlacement

        replayReceiver.onClientStateChange = { [weak self] connected in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if connected {
                    self.replayKitStatus = "读屏扩展已连接，正在等待屏幕画面…（可切到象棋 App 了）"
                } else if self.isReplayKitActive {
                    self.replayKitStatus = "广播画面已断开（若在控制中心停止直播属正常，重新点广播按钮即可）。"
                }
            }
        }
        replayReceiver.onFrame = { [weak self] image in
            Task { @MainActor [weak self] in
                guard let self, self.isReplayKitActive else { return }
                if !self.hasReceivedReplayFrame {
                    self.hasReceivedReplayFrame = true
                    self.replayKitStatus = "屏幕画面接入正常！切到 JJ象棋 后自动对齐棋盘并识别，悬浮窗实时显示正招。"
                }
                self.handleFrame(image, force: false)
            }
        }
    }

    var templateCount: Int { worker.recognizer.templateStore.count }

    // MARK: - Screen capture (iOS 27+)

    func startLiveCapture() {
        speaker.requestPermissionsIfNeeded()
        guard #available(iOS 27.0, *) else {
            statusMessage = "你的 iOS 版本低于 27：请直接用下方橙色卡片「跨 App 实时读屏（适配 iOS 18）」，无需升级系统。"
            return
        }
        #if HAS_SCREENCAPTUREKIT_IOS27
        let manager: ScreenCaptureManager
        if let existing = screenCaptureObject as? ScreenCaptureManager {
            manager = existing
        } else {
            let created = ScreenCaptureManager()
            created.onFrame = { [weak self] image in
                self?.handleFrame(image)
            }
            created.$isCapturing
                .receive(on: DispatchQueue.main)
                .assign(to: &$isLiveCapturing)
            screenCaptureObject = created
            manager = created
        }
        manager.presentFullDisplayPicker()
        statusMessage = manager.statusText
        #else
        statusMessage = "当前编译 SDK 不含 iOS 27 全屏采集接口，请直接用下方橙色卡片 ReplayKit 模式。"
        #endif
    }

    // MARK: - ReplayKit broadcast mode (iOS 18+ cross-app capture)

    func startReplayKitMode() {
        speaker.requestPermissionsIfNeeded()
        engine.prepareEngine()
        engine.runEngineSelfTest()
        startDiagnosticsTicker()
        hasReceivedReplayFrame = false
        guard replayReceiver.start() else {
            replayKitStatus = "本机读屏端口启动失败（可能被上次进程占用），请彻底关闭助手 App 后重试。"
            return
        }
        audioKeeper.start()
        isReplayKitActive = true
        // 悬浮窗立刻出现（无需等待分析结果），开播即见
        pip.start(with: renderPiPImage())
        replayKitStatus = "悬浮窗已开启！系统直播面板已自动弹出 → 选「象棋AI读屏」→「开始直播」，然后直接切到象棋 App。"
        statusMessage = "实时读屏待命：悬浮窗将实时显示正招（语音默认关闭，可在下方开关打开）。"
        presentBroadcastPicker()
    }

    /// Programmatically opens the system broadcast picker so the user only taps「开始直播」.
    private func presentBroadcastPicker() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first else { return }
        let picker: RPSystemBroadcastPickerView
        if let existing = broadcastPicker {
            picker = existing
        } else {
            picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            picker.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".broadcast" }
            picker.showsMicrophoneButton = false
            picker.alpha = 0.01
            window.addSubview(picker)
            broadcastPicker = picker
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak picker] in
            for case let button as UIButton in picker?.subviews ?? [] {
                button.sendActions(for: .touchUpInside)
            }
        }
    }

    func stopReplayKitMode() {
        replayReceiver.stop()
        audioKeeper.stop()
        isReplayKitActive = false
        engine.cancel()
        speaker.resetLastSpoken()
        pip.stop()
        replayKitStatus = "已停止实时读屏与悬浮窗。若屏幕顶部直播胶囊仍在，请长按胶囊或在控制中心手动停止直播。"
        statusMessage = "实时读屏已停止。"
    }

    func stopLiveCapture() {
        if isReplayKitActive { stopReplayKitMode() }
        #if HAS_SCREENCAPTUREKIT_IOS27
        if #available(iOS 27.0, *) {
            if let manager = screenCaptureObject as? ScreenCaptureManager {
                Task { await manager.stopCapture() }
            }
        }
        #endif
        isLiveCapturing = false
        engine.cancel()
        speaker.resetLastSpoken()
        statusMessage = "已停止实时识别与引擎分析。"
    }

    func recognizeCurrentSnapshot() {
        guard let image = latestCGImage else {
            statusMessage = "当前还没有可重新识别的截图。"
            return
        }
        statusMessage = "正在按新校准参数重新识别…"
        handleFrame(image, force: true)
    }

    func clearManualBoard() {
        engine.cancel()
        board = BoardState()
        uncertainIndices.removeAll()
        statusMessage = "棋盘已清空，可在“校对/训练”逐格摆子。"
    }

    func captureCalibrationSnapshot() {
        if let latest = latestCGImage {
            lastScreenshot = UIImage(cgImage: latest)
            statusMessage = "已抓取当前屏幕帧用于校准。"
        } else {
            statusMessage = "还没有收到屏幕帧，请先开始实时采集，或先导入一张截图。"
        }
    }

    // MARK: - Frame pipeline

    private func handleFrame(_ image: CGImage, force: Bool = false) {
        let cal = calibration
        let autoEnabled = autoCalibrationEnabled
        worker.submit(image: image, calibration: cal, autoCalibrate: autoEnabled, force: force) { [weak self] result in
            guard let result else { return }
            Task { @MainActor in
                guard let self else { return }
                self.latestCGImage = image
                if let auto = result.autoCalibration, auto != self.calibration {
                    self.calibration = auto
                    self.autoCalibrationStatus = "已自动对齐棋盘（无需手动调滑块）"
                }
                self.applyRecognition(result)
            }
        }
    }

    /// On a standard opening position, occupied squares tell us the exact piece on each square.
    /// Use that to learn the current app's skin templates automatically (no manual correction).
    private func autoLearnStartingSkin(_ result: RecognitionResult) -> Bool {
        guard result.templateHits < 24, result.featuresByLogicalIndex.count >= 30 else { return false }
        let signature = "\(calibration.minX)_\(calibration.maxX)_\(calibration.minY)_\(calibration.maxY)_\(calibration.blackAtBottom)"
        guard signature != lastAutoLearnedCalibrationKey else { return false }
        let reference = BoardState.start()
        for index in 0..<90 {
            let f = index % 9, r = index / 9
            if (reference[f, r] != nil) != (result.board[f, r] != nil) { return false }
        }
        var learned = 0
        for index in 0..<90 {
            let f = index % 9, r = index / 9
            guard let code = reference[f, r], let feature = result.featuresByLogicalIndex[index] else { continue }
            worker.recognizer.templateStore.add(pieceCode: code, feature: feature)
            learned += 1
        }
        guard learned >= 32 else { return false }
        lastAutoLearnedCalibrationKey = signature
        statusMessage = "已自动学会当前棋软皮肤（\(learned) 个棋子模板），后续对局无需校对。"
        return true
    }

    /// Majority vote over the last few frames removes glyph-classification jitter.
    /// A jittery board used to restart Pikafish on every frame, so no move ever appeared.
    private func stabilize(_ snapshot: [String?]) -> (BoardState, Set<Int>) {
        voteWindow.append(snapshot)
        if voteWindow.count > voteWindowSize { voteWindow.removeFirst() }
        let total = voteWindow.count
        var squares = [String?](repeating: nil, count: 90)
        var disagree = Set<Int>()
        for i in 0..<90 {
            var counts: [String: Int] = [:]
            var emptyCount = 0
            for snap in voteWindow {
                if let code = snap[i] {
                    counts[code, default: 0] += 1
                } else {
                    emptyCount += 1
                }
            }
            var bestCode: String? = nil
            var bestCount = emptyCount
            for code in voteKinds {
                let count = counts[code] ?? 0
                if count > bestCount {
                    bestCount = count
                    bestCode = code
                }
            }
            squares[i] = bestCode
            if bestCount < total { disagree.insert(i) }
        }
        return (BoardState(squares: squares), disagree)
    }

    private func startDiagnosticsTicker() {
        guard diagnosticsTimer == nil else { return }
        diagnosticsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPiPIfNeeded() }
        }
    }

    private func applyRecognition(_ result: RecognitionResult) {
        if autoLearnStartingSkin(result), let image = latestCGImage {
            handleFrame(image, force: true)
            return
        }
        let (stableBoard, disagree) = stabilize(result.board.squares)
        let newPlacement = stableBoard.placementFEN()
        if newPlacement == lastCandidatePlacement {
            stableCount += 1
        } else {
            lastCandidatePlacement = newPlacement
            stableCount = 1
        }

        latestFeatures = result.featuresByLogicalIndex
        board = stableBoard
        var uncertain = result.uncertainIndices
        for index in disagree where board.squares[index] != nil { uncertain.insert(index) }
        uncertainIndices = uncertain
        lastMeanScore = result.meanScore
        lastImageSizeText = result.imageSizeText
        lastSelfTestText = result.selfTestText
        if let uc = result.usedCalibration {
            lastUsedCalText = String(format: "%.3f,%.3f,%.3f,%.3f,%d",
                                     uc.minX, uc.maxX, uc.minY, uc.maxY, uc.blackAtBottom ? 1 : 0)
        }
        recognitionInfo = "模板命中 \(result.templateHits) · OCR \(result.ocrAttempts) · 待确认 \(uncertainIndices.count) · 稳定\(stableCount)"
        refreshPiPIfNeeded()

        // Toggle side-to-move only on a newly stabilized board change caused by a move.
        if stableCount >= 2 && newPlacement != lastConfirmedPlacement {
            if !lastConfirmedPlacement.isEmpty, !board.isEmptyBoard() {
                let previous = BoardState.fromFEN(lastConfirmedPlacement + " w - - 0 1")
                if let previous {
                    let movedSide = inferMoverColor(previous: previous, current: board)
                    if let movedSide, movedSide == sideToMove {
                        sideToMove = sideToMove.toggled
                    } else if movedSide != nil {
                        sideToMove = movedSide!.toggled
                    }
                }
            }
            lastConfirmedPlacement = newPlacement
            speaker.resetLastSpoken()
        }

        if stableCount < 2 {
            statusMessage = "检测到画面变化，等待棋子落子动画稳定…"
            return
        }

        statusMessage = uncertainIndices.isEmpty
            ? "局面已识别（\(sideToMove.label)行棋），正在分析正招…"
            : "局面已识别（\(uncertainIndices.count) 子低置信，按当前识别分析）"
        if autoAnalyze && newPlacement != lastAnalyzedPlacement {
            scheduleAutoAnalysis(newPlacement: newPlacement)
        }
    }

    private func inferMoverColor(previous: BoardState, current: BoardState) -> Side? {
        var removedColors: [Side] = []
        for index in 0..<90 where previous.squares[index] != current.squares[index] {
            if let old = previous.squares[index], current.squares[index] == nil ||
                current.squares[index]?.first != old.first {
                // A capture removes one color at destination, but mover is the piece that arrived.
                let f = index % 9, r = index / 9
                if let arrived = current[f, r] {
                    removedColors.append(arrived.uppercased() == arrived ? .red : .black)
                } else {
                    removedColors.append(old.uppercased() == old ? .red : .black)
                }
            }
        }
        // In a normal move, source square color matches mover and there is exactly one moving side.
        if let first = removedColors.first, removedColors.allSatisfy({ $0 == first }) {
            return first
        }
        return nil
    }

    // MARK: - Import screenshots (works on all supported iOS versions and Simulator)

    func importScreenshot(_ image: UIImage) {
        speaker.requestPermissionsIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let normalized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        guard let cgImage = normalized.cgImage else { return }
        latestCGImage = cgImage
        lastScreenshot = normalized
        statusMessage = "已导入截图并识别中…"
        handleFrame(cgImage, force: true)
    }

    func loadDemoPosition() {
        latestCGImage = nil
        latestFeatures = [:]
        uncertainIndices.removeAll()
        board = BoardState.fromFEN("r1ba1a2r/4k1n2/2n1c1b2/p1p3p1p/1p7/2P6/P3P1P1P/2C2N3/4A4/RNB1KAB1R w - - 0 1") ?? .start()
        sideToMove = .red
        lastConfirmedPlacement = board.placementFEN()
        lastCandidatePlacement = lastConfirmedPlacement
        statusMessage = "已载入演示中局。点击“立即分析”查看正招。"
        runAnalysis()
    }

    func loadFEN(_ fen: String) -> Bool {
        guard let parsed = BoardState.fromFEN(fen) else { return false }
        engine.cancel()
        board = parsed
        let parts = fen.split(separator: " ")
        if parts.count > 1, parts[1] == "b" { sideToMove = .black }
        if parts.count > 1, parts[1] == "w" { sideToMove = .red }
        uncertainIndices.removeAll()
        lastConfirmedPlacement = board.placementFEN()
        lastCandidatePlacement = lastConfirmedPlacement
        speaker.resetLastSpoken()
        statusMessage = "已载入 FEN 局面（\(sideToMove.label)行棋）。"
        return true
    }

    func resetToStart() {
        engine.cancel()
        uncertainIndices.removeAll()
        board = .start()
        sideToMove = .red
        lastConfirmedPlacement = board.placementFEN()
        lastCandidatePlacement = lastConfirmedPlacement
        speaker.resetLastSpoken()
        statusMessage = "已恢复初始局面。"
    }

    // MARK: - Manual editing + self-learning

    func applyEditToSelectedSquare(pieceCode: String?) {
        guard let index = selectedSquare else { return }
        let file = index % 9
        let rank = index / 9

        // Teach the classifier using the raw image feature from this exact screen position.
        if let pieceCode, let feature = latestFeatures[index] {
            worker.recognizer.templateStore.add(pieceCode: pieceCode, feature: feature)
            statusMessage = "已保存此棋子模板（当前共 \(templateCount) 个模板），同皮肤后续自动识别会更准。"
        }

        board[file, rank] = pieceCode
        uncertainIndices.remove(index)
        lastConfirmedPlacement = board.placementFEN()
        lastCandidatePlacement = lastConfirmedPlacement
        if autoAnalyze, uncertainIndices.isEmpty {
            runAnalysis()
        }
    }

    func clearTemplates() {
        worker.recognizer.templateStore.removeAll()
        objectWillChange.send()
        statusMessage = "已清空已学习的棋子模板。"
    }

    // MARK: - Analysis & output

    private func scheduleAutoAnalysis(newPlacement: String, force: Bool = false) {
        guard force || newPlacement != lastAnalyzedPlacement else { return }
        if engine.isThinking {
            // Do not interrupt a running search; its completion callback will re-check the board.
            return
        }
        let elapsed = Date().timeIntervalSince(lastAnalysisStart)
        if !force && elapsed < 1.6 {
            // Retry on a later recognition tick once cooldown elapses.
            let delay = 1.65 - elapsed
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.autoAnalyze else { return }
                let cur = self.board.placementFEN()
                if cur != self.lastAnalyzedPlacement && !self.engine.isThinking {
                    self.runAnalysis()
                }
            }
            return
        }
        runAnalysis(force: force)
    }

    func runAnalysis(force: Bool = false) {
        let warnings = board.validationWarnings()
        if !warnings.isEmpty {
            engine.reportIdleStatus("校验异常：\(warnings.joined(separator: "、"))")
            statusMessage = "棋盘校验未通过：" + warnings.joined(separator: "、") + "（暂停送引擎，避免无效计算）"
            refreshPiPIfNeeded()
            return
        }
        lastAnalyzedPlacement = board.placementFEN()
        lastAnalysisStart = Date()
        speaker.requestPermissionsIfNeeded()
        let side = sideToMove
        let ms = Int(movetimeMs)
        engine.analyze(board: board, side: side, movetimeMs: ms, multiPV: 3) { [weak self] best in
            guard let self else { return }
            if let best {
                self.forcedRetryCount = 0
                let isBackground = UIApplication.shared.applicationState != .active
                self.speaker.announce(
                    uci: best.uciMove,
                    notation: best.notation,
                    speechText: self.board.speechText(forUci: best.uciMove),
                    enabled: self.voiceEnabled,
                    notify: self.notificationEnabled && isBackground,
                    scoreText: best.scoreText
                )
            } else {
                // Watchdog / no result: back off, then force at most 3 retries so the
                // card can never stay on "计算中…" forever.
                self.forcedRetryCount += 1
                if self.forcedRetryCount <= 3 && self.autoAnalyze {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self, self.autoAnalyze, !self.engine.isThinking else { return }
                        self.lastAnalyzedPlacement = ""
                        self.runAnalysis(force: true)
                    }
                }
            }
            self.refreshPiPIfNeeded()
            // If board changed while the engine was thinking, schedule one follow-up analysis.
            if self.autoAnalyze, self.board.placementFEN() != self.lastAnalyzedPlacement {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, self.autoAnalyze else { return }
                    self.scheduleAutoAnalysis(newPlacement: self.board.placementFEN())
                }
            }
        }
        refreshPiPIfNeeded()
    }

    // MARK: - Picture-in-Picture floating card

    func toggleFloatingCard() {
        if pip.isActive {
            pip.stop()
        } else {
            pip.start(with: renderPiPImage())
        }
    }

    func refreshPiPIfNeeded() {
        guard pip.isPresenting else { return }
        pip.update(image: renderPiPImage())
    }

    private func renderPiPImage() -> UIImage {
        let idleHint: String
        if !engine.isThinking && (engine.engineStatus.contains("失败") || engine.engineStatus.contains("超时") || engine.engineStatus.contains("校验异常")) {
            idleHint = engine.engineStatus
        } else {
            idleHint = "得分 \(String(format: "%.2f", lastMeanScore)) · 待确认 \(uncertainIndices.count)"
        }
        let headText = engine.bestNotation.isEmpty ? (engine.isThinking ? "计算中…" : "等待支招") : engine.bestNotation
        let waitSecs = engine.isThinking ? Int(Date().timeIntervalSince(lastAnalysisStart)) : 0
        let diag1 = "稳定\(stableCount) · 得分\(String(format: "%.2f", lastMeanScore)) · 待确认\(uncertainIndices.count) · 分析#\(engine.analysisSerial)\(engine.isThinking ? " 等待\(waitSecs)s" : "")"
        let diag2 = (lastSelfTestText.isEmpty ? "自检运行中…" : lastSelfTestText) + " · " + engine.engineSelfTestText
        let diag3 = "帧 \(lastImageSizeText) 网格 \(lastUsedCalText)"
        return PiPCardRenderer.image(
            bestNotation: headText,
            scoreText: engine.scoreText,
            depthText: engine.isThinking ? "引擎计算中" : (engine.candidates.first.map { "深度 \($0.depth)" } ?? ""),
            subLine: engine.bestUci.isEmpty ? idleHint : "\(engine.bestUci) · 副招 \(engine.candidates.dropFirst().prefix(2).map(\.notation).joined(separator: " / "))",
            diagLine1: diag1,
            diagLine2: diag2,
            diagLine3: diag3,
            board: board,
            segment: bestSegment,
            blackAtBottom: calibration.blackAtBottom
        )
    }

    var bestSegment: MoveSegment? {
        guard !engine.bestUci.isEmpty else { return nil }
        return board.visualMove(forUci: engine.bestUci, blackAtBottom: calibration.blackAtBottom)
    }
}

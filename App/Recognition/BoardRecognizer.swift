import CoreGraphics
import Foundation
import Vision

struct RecognitionResult {
    var board: BoardState
    var uncertainIndices: Set<Int>   // logical index rank*9+file
    var featuresByLogicalIndex: [Int: [Float]]
    var templateHits: Int
    var ocrAttempts: Int
    var autoCalibration: BoardCalibration? = nil

    var confidenceHint: Double {
        let occupied = board.squares.compactMap { $0 }.count
        guard occupied > 0 else { return 0 }
        let clear = Double(occupied - uncertainIndices.count) / Double(occupied)
        return clear
    }
}

final class BoardRecognizer {
    let templateStore = PieceTemplateStore()

    private let dimension = 20 // 20x20 cells x 2 ink channels = 800 features
    private let templateThreshold: Float = 0.74
    private let confidentTemplateThreshold: Float = 0.84
    private let maxOCRPerFrame = 36

    // MARK: - Frame fingerprint (cheap change detector)

    func fingerprint(image: CGImage, calibration: BoardCalibration) -> [UInt8] {
        let rect = calibration.boardRect(in: CGSize(width: image.width, height: image.height)).integral
        guard let patch = image.cropping(to: rect) else { return [] }
        let size = 24
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let ctx = CGContext(
            data: &pixels, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(patch, in: CGRect(x: 0, y: 0, width: size, height: size))
        var gray = [UInt8](repeating: 0, count: size * size)
        for i in 0..<(size * size) {
            gray[i] = UInt8((Int(pixels[i * 4]) * 3 + Int(pixels[i * 4 + 1]) * 6 + Int(pixels[i * 4 + 2])) / 10)
        }
        return gray
    }

    static func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return .infinity }
        var sum = 0
        for i in a.indices { sum += abs(Int(a[i]) - Int(b[i])) }
        return Double(sum) / Double(a.count)
    }

    // MARK: - Full board recognition

    func recognize(image: CGImage, calibration: BoardCalibration) -> RecognitionResult {
        let imageSize = CGSize(width: image.width, height: image.height)
        var board = BoardState()
        var uncertain = Set<Int>()
        var featuresByIndex: [Int: [Float]] = [:]
        var templateHits = 0
        var ocrAttempts = 0

        for visualRow in 0..<10 {
            for visualCol in 0..<9 {
                let logical = BoardState.visualToLogical(
                    col: visualCol, row: visualRow, blackAtBottom: calibration.blackAtBottom
                )
                let logicalIndex = logical.rank * 9 + logical.file
                let rect = calibration.patchRect(col: visualCol, row: visualRow, in: imageSize)
                let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                guard rect.width >= 8, rect.height >= 8,
                      imageBounds.contains(rect),
                      let patch = image.cropping(to: rect),
                      let rgba = renderRGBA(patch, size: 64) else { continue }

                let analysis = analyzePixels(rgba)
                guard analysis.occupied else { continue }

                featuresByIndex[logicalIndex] = analysis.feature

                // Confident learned template first (fast, exact for the learned skin).
                var templateCode: String?
                var fallbackCode: String?
                if let hit = templateStore.match(feature: analysis.feature, isRed: analysis.isRed),
                   let code = Self.mapKindAndColor(kind: String(hit.code.uppercased().prefix(1)), isRed: analysis.isRed) {
                    if hit.score >= confidentTemplateThreshold {
                        templateCode = code
                    } else if hit.score >= templateThreshold {
                        fallbackCode = code
                    }
                }
                if let code = templateCode {
                    board[logical.file, logical.rank] = code
                    templateHits += 1
                    continue
                }

                // JJ象棋 uses calligraphic glyphs whose ink blobs are too similar for generic
                // templates, so Vision OCR takes priority until the skin's own templates are learned.
                var kind: String?
                if ocrAttempts < maxOCRPerFrame {
                    ocrAttempts += 1
                    kind = recognizeKindWithOCR(rgba)
                }
                if let kind,
                   let code = Self.mapKindAndColor(kind: kind, isRed: analysis.isRed) {
                    board[logical.file, logical.rank] = code
                    continue
                }
                if let fallbackCode {
                    board[logical.file, logical.rank] = fallbackCode
                    templateHits += 1
                    continue
                }

                // Keep a visible placeholder, but flag it so auto-play never silently trusts it.
                board[logical.file, logical.rank] = analysis.isRed ? "P" : "p"
                uncertain.insert(logicalIndex)
            }
        }

        return RecognitionResult(
            board: board,
            uncertainIndices: uncertain,
            featuresByLogicalIndex: featuresByIndex,
            templateHits: templateHits,
            ocrAttempts: ocrAttempts
        )
    }

    // MARK: - Pixel ink analysis

    private struct PatchAnalysis {
        let occupied: Bool
        let isRed: Bool
        let feature: [Float]
        let discRedness: Float   // average R-G of warm disc pixels, for skins with faint glyphs
    }

    private func renderRGBA(_ image: CGImage, size: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let ctx = CGContext(
            data: &pixels, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        // Flip CTM so row 0 in memory corresponds to the visual top of the piece.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return pixels
    }

    private func analyzePixels(_ rgba: [UInt8]) -> PatchAnalysis {
        let n = dimension
        var redGrid = [Float](repeating: 0, count: n * n)
        var darkGrid = [Float](repeating: 0, count: n * n)
        var sampleCounts = [Float](repeating: 0, count: n * n)
        var quadrantInk = [Int](repeating: 0, count: 4)
        var redTotal = 0, darkTotal = 0
        var warmInner = 0, innerCount = 0, warmRing = 0, ringCount = 0, rednessSum = 0

        for y in 0..<64 {
            for x in 0..<64 {
                let dx = x - 32, dy = y - 32
                let dist2 = dx * dx + dy * dy
                if dist2 > 30 * 30 { continue }
                // Exclude grid crosshair bands passing through intersection centers.
                if abs(dx) <= 3 || abs(dy) <= 3 { continue }

                let offset = (y * 64 + x) * 4
                let r = Int(rgba[offset]), g = Int(rgba[offset + 1]), b = Int(rgba[offset + 2])
                let isVividRed = (r > 110 && r - g >= 50 && g < 130)
                let isDarkInk = (r < 100 && g < 100 && b < 100) ||
                    (max(r, max(g, b)) - min(r, min(g, b)) > 50 && min(r, min(g, b)) < 112 && r - g < 18)

                let warmBalance = ((r - b) + (g - b)) / 2
                let isWarmDisc = (r > 100 && b < 175 && warmBalance > 18)
                if dist2 <= 22 * 22 {
                    innerCount += 1
                    if isWarmDisc {
                        warmInner += 1
                        rednessSum += r - g
                    }
                } else if dist2 >= 24 * 24 {
                    ringCount += 1
                    if isWarmDisc { warmRing += 1 }
                }

                let gx = min(n - 1, x * n / 64)
                let gy = min(n - 1, y * n / 64)
                let cell = gy * n + gx
                sampleCounts[cell] += 1

                if isVividRed {
                    redGrid[cell] += 1
                    redTotal += 1
                    quadrantInk[(y < 32 ? 0 : 2) + (x < 32 ? 0 : 1)] += 1
                } else if isDarkInk {
                    darkGrid[cell] += 1
                    darkTotal += 1
                    quadrantInk[(y < 32 ? 0 : 2) + (x < 32 ? 0 : 1)] += 1
                }
            }
        }

        let innerRatio = Float(warmInner) / Float(max(1, innerCount))
        let ringRatio = Float(warmRing) / Float(max(1, ringCount))
        let discRedness = warmInner > 0 ? Float(rednessSum) / Float(warmInner) : 0
        // Reject green/wood board texture: real wooden discs have a warm R-G tint,
        // while empty board squares score near zero or negative.
        let discOccupied = (innerRatio - ringRatio) > 0.10 && innerRatio > 0.35 && discRedness > 18

        let quadrantsHit = quadrantInk.filter { $0 >= 12 }.count
        let inkOccupied = quadrantsHit >= 3 && (redTotal + darkTotal) >= 120
        let occupied = inkOccupied || discOccupied
        // On JJ象棋 wooden discs, red ink contributes warm pixels on black pieces too,
        // so the ink ratio can flip black pawns/cannons to red. The disc's average R-G
        // tint separates the two sides cleanly (~70 for red, ~34 for black, ~0 for board).
        let isRed: Bool
        if discRedness > 18 {
            isRed = discRedness > 50
        } else {
            isRed = (redTotal + darkTotal) >= 60
                ? redTotal > Int(Double(darkTotal) * 0.65)
                : false
        }

        var feature = [Float](repeating: 0, count: n * n * 2)
        for i in 0..<(n * n) {
            let denom = max(sampleCounts[i], 1)
            feature[i] = redGrid[i] / denom
            feature[n * n + i] = darkGrid[i] / denom
        }
        return PatchAnalysis(occupied: occupied, isRed: isRed, feature: feature, discRedness: discRedness)
    }

    // MARK: - Vision OCR fallback for unseen pieces

    private func recognizeKindWithOCR(_ rgba: [UInt8]) -> String? {
        // Normalize ink to black-on-white so different skins/fonts OCR better.
        var clean = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for i in 0..<(64 * 64) {
            let r = Int(rgba[i * 4]), g = Int(rgba[i * 4 + 1]), b = Int(rgba[i * 4 + 2])
            let red = (r > 110 && r - g >= 50 && g < 130)
            let dark = (r < 110 && g < 105 && b < 100)
            if red || dark {
                clean[i * 4] = 0; clean[i * 4 + 1] = 0; clean[i * 4 + 2] = 0
            }
        }
        guard let small = makeImage(rgba: clean, size: 64) else { return nil }

        // Upscale with white margin (Vision text detector dislikes border-touching glyphs).
        let canvasSize = 160
        var canvas = [UInt8](repeating: 255, count: canvasSize * canvasSize * 4)
        guard let ctx = CGContext(
            data: &canvas, width: canvasSize, height: canvasSize, bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
        ctx.translateBy(x: 0, y: CGFloat(canvasSize))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(small, in: CGRect(x: 24, y: 24, width: 112, height: 112))
        guard let finalImage = ctx.makeImage() else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans"]
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: finalImage, options: [:])
        try? handler.perform([request])

        let observations = request.results ?? []
        for observation in observations {
            for candidate in observation.topCandidates(3) {
                for ch in candidate.string {
                    if let kind = Self.kindFromCharacter(ch) { return kind }
                }
            }
        }
        return nil
    }

    private func makeImage(rgba: [UInt8], size: Int) -> CGImage? {
        var data = rgba
        guard let ctx = CGContext(
            data: &data, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        return ctx.makeImage()
    }

    static func kindFromCharacter(_ ch: Character) -> String? {
        switch ch {
        case "帅", "帥": return "K"
        case "将", "將": return "K"
        case "仕", "士": return "A"
        case "相", "象": return "B"
        case "俥", "車", "车": return "R"
        case "傌", "馬", "马": return "N"
        case "炮", "砲": return "C"
        case "兵", "卒": return "P"
        default: return nil
        }
    }

    static func mapKindAndColor(kind: String, isRed: Bool) -> String? {
        guard kind.count == 1, let ch = kind.first, BoardState.pieceChars.contains(ch) else { return nil }
        return isRed ? kind : kind.lowercased()
    }
}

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

    private let maxOCRPerFrame = 6
    private static let kinds = ["K", "R", "N", "B", "A", "C", "P"]
    private static let caps: [String: Int] = [
        "K": 1, "R": 2, "N": 2, "B": 2, "A": 2, "C": 2, "P": 5
    ]
    private static let variantSides: [Double] = [38.0, 42.0, 46.0]

    private struct GlyphSample {
        let variants: [[Float]]
    }

    private lazy var builtInGrouped: [String: [GlyphSample]] = {
        var grouped: [String: [GlyphSample]] = [:]
        for entry in BuiltInPieceTemplates.entries {
            guard let first = entry.code.first else { continue }
            let isRed = first.isUppercase
            let kind = String(first).uppercased()
            let key = (isRed ? "R_" : "B_") + kind
            grouped[key, default: []].append(GlyphSample(variants: entry.variants))
        }
        return grouped
    }()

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

    private struct PendingPiece {
        let file: Int
        let rank: Int
        let logicalIndex: Int
        let isRed: Bool
        let rgba: [UInt8]
        let variants: [[Float]]?
        let scores: [String: Float]
        let feature: [Float]
    }

    func recognize(image: CGImage, calibration: BoardCalibration) -> RecognitionResult {
        let imageSize = CGSize(width: image.width, height: image.height)
        var pending: [PendingPiece] = []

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

                guard let (occupied, isRed) = occupancyAndColor(rgba), occupied else { continue }
                let mask = glyphMask(rgba, isRed: isRed)
                let variants = glyphVariants(from: mask)
                var scores: [String: Float] = [:]
                if let variants {
                    scores = scoreKinds(variants: variants, isRed: isRed)
                }
                let flat = variants?.flatMap { $0 } ?? []
                pending.append(PendingPiece(
                    file: logical.file, rank: logical.rank, logicalIndex: logicalIndex,
                    isRed: isRed, rgba: rgba, variants: variants, scores: scores, feature: flat
                ))
            }
        }

        var board = BoardState()
        var uncertain = Set<Int>()
        var featuresByIndex: [Int: [Float]] = [:]
        var templateHits = 0
        var ocrAttempts = 0

        // Group by piece color so piece-count limits are enforced per side.
        for isRedGroup in [true, false] {
            let groupIdx = pending.indices.filter { pending[$0].isRed == isRedGroup }
            guard !groupIdx.isEmpty else { continue }
            let scoreList = groupIdx.map { pending[$0].scores }
            let assignedKinds = Self.applyPieceCountConstraints(scoreList)

            for (pos, pIndex) in groupIdx.enumerated() {
                let item = pending[pIndex]
                var assignedKind = assignedKinds[pos]
                let assignedScore = item.scores[assignedKind] ?? 0

                if item.variants == nil || item.scores.isEmpty {
                    // Very faint glyph fallback: try Vision OCR once before placing a placeholder.
                    if ocrAttempts < maxOCRPerFrame {
                        ocrAttempts += 1
                        if let kind = recognizeKindWithOCR(item.rgba) {
                            assignedKind = kind
                        }
                    }
                }

                let code = isRedGroup ? assignedKind : assignedKind.lowercased()
                board[item.file, item.rank] = code
                featuresByIndex[item.logicalIndex] = item.feature

                if assignedScore >= 0.25 && !item.scores.isEmpty {
                    templateHits += 1
                }
                if item.variants == nil || item.scores.isEmpty || assignedScore < 0.20 {
                    uncertain.insert(item.logicalIndex)
                }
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

    // MARK: - Pixel occupancy, color and glyph feature

    private func renderRGBA(_ image: CGImage, size: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let ctx = CGContext(
            data: &pixels, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        // CTM flip puts row 0 in memory at the visual top of the piece.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return pixels
    }

    private func occupancyAndColor(_ rgba: [UInt8]) -> (Bool, Bool)? {
        guard rgba.count >= 64 * 64 * 4 else { return nil }
        var quadrantInk = [Int](repeating: 0, count: 4)
        var redTotal = 0, darkTotal = 0
        var warmInner = 0, innerCount = 0, warmRing = 0, ringCount = 0, rednessSum = 0

        for y in 0..<64 {
            for x in 0..<64 {
                let dx = x - 32, dy = y - 32
                let dist2 = dx * dx + dy * dy
                if dist2 > 30 * 30 { continue }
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

                if isVividRed {
                    redTotal += 1
                    quadrantInk[(y < 32 ? 0 : 2) + (x < 32 ? 0 : 1)] += 1
                } else if isDarkInk {
                    darkTotal += 1
                    quadrantInk[(y < 32 ? 0 : 2) + (x < 32 ? 0 : 1)] += 1
                }
            }
        }

        let innerRatio = Float(warmInner) / Float(max(1, innerCount))
        let ringRatio = Float(warmRing) / Float(max(1, ringCount))
        let discRedness = warmInner > 0 ? Float(rednessSum) / Float(warmInner) : 0
        let discOccupied = (innerRatio - ringRatio) > 0.10 && innerRatio > 0.35 && discRedness > 18
        let quadrantsHit = quadrantInk.filter { $0 >= 12 }.count
        let inkOccupied = quadrantsHit >= 3 && (redTotal + darkTotal) >= 120
        let occupied = inkOccupied || discOccupied
        let isRed: Bool
        if discRedness > 18 {
            isRed = discRedness > 50
        } else if (redTotal + darkTotal) >= 60 {
            isRed = redTotal > Int(Double(darkTotal) * 0.65)
        } else {
            isRed = false
        }
        return (occupied, isRed)
    }

    private func glyphMask(_ rgba: [UInt8], isRed: Bool) -> [Int] {
        var src = [Int](repeating: 0, count: 4096)
        var hist = [Int](repeating: 0, count: 32)
        for y in 0..<64 {
            let dy = Double(y) - 31.5
            for x in 0..<64 {
                let dx = Double(x) - 31.5
                let d2 = dx * dx + dy * dy
                if d2 > 900.0 { continue }
                let o = (y * 64 + x) * 4
                let r = Int(rgba[o]), g = Int(rgba[o + 1]), b = Int(rgba[o + 2])
                let ok: Bool
                if isRed {
                    ok = (r - g) >= 60 && r > 95 && g < 155
                } else {
                    ok = (299 * r + 587 * g + 114 * b) < 66000 && (r - g) < 35
                }
                if ok {
                    src[y * 64 + x] = 1
                    let radius = Int(sqrt(d2))
                    if radius >= 0 && radius < 32 { hist[radius] += 1 }
                }
            }
        }

        var bestRc: Int? = nil
        var bestV: Double = 0
        for rc in 21..<29 {
            let v = Double(hist[rc - 1] + hist[rc] + hist[rc + 1]) / 3.0
            if v > bestV {
                bestV = v
                bestRc = rc
            }
        }

        var out = [Int](repeating: 0, count: 4096)
        for y in 0..<64 {
            let dy = Double(y) - 31.5
            for x in 0..<64 {
                let dx = Double(x) - 31.5
                let d = sqrt(dx * dx + dy * dy)
                if d > 26.5 { continue }
                if let rc = bestRc, abs(d - Double(rc)) <= 2.2 { continue }
                out[y * 64 + x] = src[y * 64 + x]
            }
        }
        return out
    }

    private func glyphVariants(from mask: [Int]) -> [[Float]]? {
        var xs: [Int] = []
        var ys: [Int] = []
        xs.reserveCapacity(400)
        ys.reserveCapacity(400)
        for i in 0..<4096 where mask[i] != 0 {
            xs.append(i % 64)
            ys.append(i / 64)
        }
        guard xs.count >= 25 else { return nil }
        xs.sort()
        ys.sort()
        let mx = Double(xs[xs.count / 2])
        let my = Double(ys[ys.count / 2])
        let grid = 32

        var result: [[Float]] = []
        for side in Self.variantSides {
            let top = my - side / 2.0
            let left = mx - side / 2.0
            var acc = [Double](repeating: 0, count: grid * grid)
            var cnt = [Int](repeating: 0, count: grid * grid)

            let yStart = max(0, Int(floor(top)))
            let yEnd = min(64, Int(ceil(top + side)))
            let xStart = max(0, Int(floor(left)))
            let xEnd = min(64, Int(ceil(left + side)))
            guard yEnd > yStart, xEnd > xStart else { return nil }

            for y in yStart..<yEnd {
                let gy = min(grid - 1, Int((Double(y) - top) * Double(grid) / side))
                for x in xStart..<xEnd {
                    let gx = min(grid - 1, Int((Double(x) - left) * Double(grid) / side))
                    let k = gy * grid + gx
                    acc[k] += Double(mask[y * 64 + x])
                    cnt[k] += 1
                }
            }
            var v = [Float](repeating: 0, count: grid * grid)
            var sum: Double = 0
            for i in 0..<(grid * grid) {
                v[i] = cnt[i] > 0 ? Float(acc[i] / Double(cnt[i])) : 0
                sum += Double(v[i])
            }
            let mean = sum / Double(v.count)
            var centered = v.map { Float(Double($0) - mean) }
            var normSq: Double = 0
            for value in centered { normSq += Double(value * value) }
            let norm = sqrt(normSq)
            guard norm > 1e-6 else { return nil }
            for i in centered.indices { centered[i] = Float(Double(centered[i]) / norm) }
            result.append(centered)
        }
        return result
    }

    private func scoreKinds(variants: [[Float]], isRed: Bool) -> [String: Float] {
        guard variants.count == 3 else { return [:] }
        var scores: [String: Float] = [:]
        let colorPrefix = isRed ? "R_" : "B_"
        for kind in Self.kinds {
            guard let samples = builtInGrouped[colorPrefix + kind], !samples.isEmpty else {
                scores[kind] = 0
                continue
            }
            var kindSum: Float = 0
            for vi in 0..<3 {
                let q = variants[vi]
                var best1: Float = -2
                var best2: Float = -2
                for sample in samples {
                    let t = sample.variants[vi]
                    var dot: Float = 0
                    for j in 0..<1024 { dot += q[j] * t[j] }
                    if dot > best1 {
                        best2 = best1
                        best1 = dot
                    } else if dot > best2 {
                        best2 = dot
                    }
                }
                let topAvg: Float
                if samples.count >= 2 {
                    topAvg = (best1 + max(best2, -2)) / 2.0
                } else {
                    topAvg = best1
                }
                kindSum += topAvg
            }
            scores[kind] = kindSum / 3.0
        }
        return scores
    }

    // MARK: - Board legality constraints (piece counts per side)

    private static func applyPieceCountConstraints(_ scoreList: [[String: Float]]) -> [String] {
        let n = scoreList.count
        if n == 0 { return [] }
        var assigned = scoreList.map { bestKind(in: $0, allowed: Set(kinds)) }

        for _ in 0..<80 {
            var count: [String: Int] = [:]
            for kind in assigned { count[kind, default: 0] += 1 }
            let kCount = count["K", default: 0]

            if kCount != 1 {
                if kCount == 0 {
                    var bestIdx = 0
                    var bestVal = scoreList[0]["K"] ?? -9
                    for i in 1..<n {
                        let val = scoreList[i]["K"] ?? -9
                        if val > bestVal { bestVal = val; bestIdx = i }
                    }
                    assigned[bestIdx] = "K"
                    continue
                } else {
                    let kIndices = (0..<n).filter { assigned[$0] == "K" }
                    var keep = kIndices[0]
                    var bestMargin = Float(-1_000_000)
                    let nonK = Set(kinds.filter { $0 != "K" })
                    for i in kIndices {
                        let otherBest = scoreList[i].reduce(Float(-9)) { acc, pair in
                            nonK.contains(pair.key) ? max(acc, pair.value) : acc
                        }
                        let margin = (scoreList[i]["K"] ?? 0) - otherBest
                        if margin > bestMargin { bestMargin = margin; keep = i }
                    }
                    for i in kIndices where i != keep {
                        let allowed = Set(kinds.filter { $0 != "K" && count[$0, default: 0] < (caps[$0] ?? 1) })
                        if !allowed.isEmpty {
                            let alt = bestKind(in: scoreList[i], allowed: allowed)
                            assigned[i] = alt
                        }
                    }
                    continue
                }
            }

            let over = kinds.filter { count[$0, default: 0] > (caps[$0] ?? 99) }
            if over.isEmpty { break }
            var bestMove: (loss: Float, index: Int, alt: String)? = nil
            for kd in over {
                for i in 0..<n where assigned[i] == kd {
                    for alt in kinds {
                        if alt == kd || count[alt, default: 0] >= (caps[alt] ?? 99) { continue }
                        let loss = (scoreList[i][kd] ?? 0) - (scoreList[i][alt] ?? 0)
                        if bestMove == nil || loss < bestMove!.loss {
                            bestMove = (loss, i, alt)
                        }
                    }
                }
            }
            guard let move = bestMove else { break }
            assigned[move.index] = move.alt
        }
        return assigned
    }

    private static func bestKind(in scores: [String: Float], allowed: Set<String>) -> String {
        var best = kinds[0]
        var bestVal = Float(-1_000_000)
        for kd in kinds where allowed.contains(kd) {
            let v = scores[kd] ?? 0
            if v > bestVal { bestVal = v; best = kd }
        }
        return best
    }

    // MARK: - Vision OCR fallback for faint pieces

    private func recognizeKindWithOCR(_ rgba: [UInt8]) -> String? {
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

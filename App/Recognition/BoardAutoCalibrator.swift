import CoreGraphics
import Foundation

/// Automatic board grid detection for chess apps (including JJ象棋 wooden-disc skins).
/// Finds the 9x10 intersection grid and board orientation from a single frame,
/// with no manual slider adjustment required.
struct AutoCalibrationResult {
    let calibration: BoardCalibration
    let confidence: Double     // mean circular-disc response at the 90 intersections
    let discHits: Int          // number of intersections with a detected circular piece
}

enum BoardAutoCalibrator {

    private struct Candidate {
        let start: Float
        let step: Float
        let score: Float
    }

    /// Downsamples the frame and detects the board automatically.
    static func calibrate(image: CGImage) -> AutoCalibrationResult? {
        let maxSide = 420
        let scale = min(1.0, CGFloat(maxSide) / CGFloat(max(image.width, image.height)))
        let w = max(64, Int(round(CGFloat(image.width) * scale)))
        let h = max(64, Int(round(CGFloat(image.height) * scale)))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return calibrate(rgba: rgba, width: w, height: h)
    }

    /// Pure pixel entry point (also usable for unit tests with synthetic frames).
    static func calibrate(rgba: [UInt8], width w: Int, height h: Int) -> AutoCalibrationResult? {
        guard rgba.count >= w * h * 4, w >= 64, h >= 64 else { return nil }

        // Warm wooden/amber disc response: pieces are warm against green/grey boards.
        var warm = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            let r = Float(rgba[o]), g = Float(rgba[o + 1]), b = Float(rgba[o + 2])
            let wb = ((r - b) + (g - b)) * 0.5
            if r > 100 && b < 175 && wb > 18 {
                warm[i] = min(1.0, max(0.0, (wb - 18.0) / 45.0))
            }
        }

        // Integral image for fast box sums.
        let rowStride = w + 1
        var integral = [Float](repeating: 0, count: rowStride * (h + 1))
        for y in 0..<h {
            var acc: Float = 0
            let base = y * rowStride
            let next = (y + 1) * rowStride
            let rowBase = y * w
            for x in 0..<w {
                acc += warm[rowBase + x]
                integral[next + x + 1] = integral[base + x + 1] + acc
            }
        }

        func rectSum(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> (Float, Int) {
            let ax = max(0, min(w, x0)), bx = max(0, min(w, x1))
            let ay = max(0, min(h, y0)), by = max(0, min(h, y1))
            if bx <= ax || by <= ay { return (0, 0) }
            let area = (bx - ax) * (by - ay)
            let s = integral[by * rowStride + bx] - integral[ay * rowStride + bx]
                  - integral[by * rowStride + ax] + integral[ay * rowStride + ax]
            return (s, area)
        }

        // Disc detector: warm center minus warm surrounding ring rejects large warm banners.
        let ri = max(5, Int(round(Float(w) * 0.036)))
        let rm = max(7, Int(round(Float(w) * 0.046)))
        let ro = max(9, Int(round(Float(w) * 0.056)))

        var response = [Float](repeating: 0, count: w * h)
        for y in ro..<(h - ro) {
            for x in ro..<(w - ro) {
                let (si, ni) = rectSum(x - ri, y - ri, x + ri, y + ri)
                let (sm, nm) = rectSum(x - rm, y - rm, x + rm, y + rm)
                let (so, no) = rectSum(x - ro, y - ro, x + ro, y + ro)
                let inner = si / Float(max(1, ni))
                let ring = (so - sm) / Float(max(1, no - nm))
                response[y * w + x] = max(0, inner - ring)
            }
        }

        var colProfile = [Float](repeating: 0, count: w)
        var rowProfile = [Float](repeating: 0, count: h)
        for y in 0..<h {
            let rowBase = y * w
            for x in 0..<w {
                let v = response[rowBase + x]
                colProfile[x] += v
                rowProfile[y] += v
            }
        }

        func profileAt(_ prof: [Float], _ pos: Float) -> Float {
            let c = Int(round(pos))
            let a = max(0, c - 1)
            let b = min(prof.count, c + 2)
            if b <= a { return 0 }
            var s: Float = 0
            for i in a..<b { s += prof[i] }
            return s / Float(b - a)
        }

        func candidates(in prof: [Float], count: Int,
                        startRange: (Float, Float), stepRange: (Float, Float),
                        topK: Int = 30) -> [Candidate] {
            var found: [(Float, Float, Float)] = []
            let sLow = max(0, Int(startRange.0)), sHigh = min(prof.count - 1, Int(startRange.1))
            let stLow = max(1, Int(stepRange.0 * 4)), stHigh = max(1, Int(stepRange.1 * 4))
            guard sLow <= sHigh, stLow <= stHigh else { return [] }
            for s in stride(from: sLow, through: sHigh, by: 2) {
                for sti in stLow...stHigh {
                    let step = Float(sti) / 4.0
                    if Float(s) + Float(count - 1) * step >= Float(prof.count - 3) { continue }
                    var total: Float = 0
                    for k in 0..<count { total += profileAt(prof, Float(s) + Float(k) * step) }
                    found.append((total / Float(count), Float(s), step))
                }
            }
            found.sort { $0.0 > $1.0 }
            var out: [Candidate] = []
            for item in found {
                let duplicate = out.contains { abs(item.1 - $0.start) <= 3 && abs(item.2 - $0.step) <= 1.5 }
                if duplicate { continue }
                out.append(Candidate(start: item.1, step: item.2, score: item.0))
                if out.count >= topK { break }
            }
            return out
        }

        let fw = Float(w), fh = Float(h)
        let colCands = candidates(in: colProfile, count: 9,
                                  startRange: (fw * 0.03, fw * 0.25),
                                  stepRange: (fw * 0.055, fw * 0.125))
        guard !colCands.isEmpty else { return nil }
        let refStep = colCands[0].step
        let rowCands = candidates(in: rowProfile, count: 10,
                                  startRange: (fh * 0.10, fh * 0.45),
                                  stepRange: (refStep * 0.82, refStep * 1.22))
        guard !rowCands.isEmpty else { return nil }

        var bestScore: Float = -1_000_000
        var best: (Float, Float, Float, Float, Float, Int)?
        for cx in colCands {
            for cy in rowCands {
                let ratio = cx.step / max(cy.step, 0.001)
                if ratio < 0.85 || ratio > 1.22 { continue }
                if cx.start < fw * 0.015 || cy.start < fh * 0.06 { continue }
                if cx.start + 8 * cx.step > fw * 0.985 || cy.start + 9 * cy.step > fh * 0.965 { continue }
                var total: Float = 0
                var hits = 0
                var samples = 0
                for r in 0..<10 {
                    for c in 0..<9 {
                        let x = Int(round(cx.start + Float(c) * cx.step))
                        let y = Int(round(cy.start + Float(r) * cy.step))
                        guard x >= 0, x < w, y >= 0, y < h else { continue }
                        let v = response[y * w + x]
                        total += v
                        if v > 0.12 { hits += 1 }
                        samples += 1
                    }
                }
                guard samples > 0 else { continue }
                let mean = total / Float(samples)
                let score = mean + 0.002 * Float(hits) - 0.25 * abs(log(ratio))
                if score > bestScore {
                    bestScore = score
                    best = (cx.start, cx.step, cy.start, cy.step, mean, hits)
                }
            }
        }
        guard let b = best, b.4 >= 0.08 else { return nil }
        let (x0, sx, y0, sy, meanResponse, hits) = b

        // Orientation: compare red ink in the top 3 rows vs bottom 3 rows.
        let rad = max(4, Int(min(sx, sy) * 0.28))
        var topRed = 0, topDark = 0, bottomRed = 0, bottomDark = 0
        for r in [0, 1, 2, 7, 8, 9] {
            for c in 0..<9 {
                let cx = Int(round(x0 + Float(c) * sx))
                let cy = Int(round(y0 + Float(r) * sy))
                let (red, dark) = inkAt(cx, cy, radius: rad, rgba: rgba, width: w, height: h)
                if r < 3 {
                    topRed += red; topDark += dark
                } else {
                    bottomRed += red; bottomDark += dark
                }
            }
        }
        let blackAtBottom = Float(topRed) > Float(bottomRed) * 1.35 &&
                            Float(topRed) > Float(topDark) * 0.35

        let minX = Double(x0) / Double(w)
        let maxX = Double(x0 + 8 * sx) / Double(w)
        let minY = Double(y0) / Double(h)
        let maxY = Double(y0 + 9 * sy) / Double(h)
        let calibration = BoardCalibration(
            minX: minX, maxX: maxX, minY: minY, maxY: maxY,
            blackAtBottom: blackAtBottom
        ).sanitized()

        return AutoCalibrationResult(calibration: calibration,
                                     confidence: Double(meanResponse),
                                     discHits: hits)
    }

    private static func inkAt(_ x: Int, _ y: Int, radius: Int,
                              rgba: [UInt8], width w: Int, height h: Int) -> (Int, Int) {
        var red = 0, dark = 0
        let y0 = max(0, y - radius), y1 = min(h, y + radius + 1)
        let x0 = max(0, x - radius), x1 = min(w, x + radius + 1)
        for yy in y0..<y1 {
            for xx in x0..<x1 {
                let o = (yy * w + xx) * 4
                let r = Int(rgba[o]), g = Int(rgba[o + 1]), b = Int(rgba[o + 2])
                if r > 110 && r - g > 55 && g < 125 {
                    red += 1
                } else if r < 90 && g < 90 && b < 90 {
                    dark += 1
                }
            }
        }
        return (red, dark)
    }
}

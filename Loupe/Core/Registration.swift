import Foundation
import simd

/// Image-to-image homography estimation tuned for documents:
/// coarse global translation on a small pyramid level, then guided patch matching (NCC)
/// on two finer levels with RANSAC. Works on repetitive text because the search windows
/// stay small around a good prediction.
enum Registration {
    static let levels = 4

    struct Result {
        var h: Mat3          // maps `cur` pixels -> `ref` pixels (level 0)
        var inliers: Int
        var total: Int
    }

    /// - Parameters:
    ///   - cur: pyramid of the moving image (level 0 first)
    ///   - ref: pyramid of the reference image
    ///   - initial: prediction of cur -> ref at level 0
    ///   - coarseRadius: translation search radius at the coarsest level (pixels at that level)
    static func register(cur: [GrayImage], ref: [GrayImage], initial: Mat3, coarseRadius: Int) -> Result? {
        var h = initial
        let top = levels - 1
        let s = pow(0.5, Double(top))
        if coarseRadius > 0 {
            let hTop = H3.atScale(h, s)
            guard let t = coarseTranslation(cur: cur[top], ref: ref[top], h: hTop, radius: coarseRadius) else { return nil }
            h = H3.translation(t.x / s, t.y / s) * h
        }
        // Level 1 (half resolution).
        let h1 = H3.atScale(h, 0.5)
        let f1 = features(cur[1], gridX: 7, gridY: 11, margin: 12)
        let c1 = match(cur: cur[1], ref: ref[1], h: h1, features: f1, patchRadius: 5, searchRadius: 5)
        guard let (fit1, mask1) = H3.ransac(c1.map { $0.0 }, c1.map { $0.1 }, threshold: 1.5),
              mask1.filter({ $0 }).count >= 10 else { return nil }
        h = H3.atScale(fit1, 2)
        // Level 0.
        let f0 = features(cur[0], gridX: 9, gridY: 15, margin: 14)
        let c0 = match(cur: cur[0], ref: ref[0], h: h, features: f0, patchRadius: 6, searchRadius: 3)
        guard let (fit0, mask0) = H3.ransac(c0.map { $0.0 }, c0.map { $0.1 }, threshold: 1.5) else { return nil }
        let n = mask0.filter { $0 }.count
        guard n >= 15 else { return nil }
        return Result(h: fit0, inliers: n, total: c0.count)
    }

    /// Best integer translation t so that cur(p) ~ ref(h(p) + t), by NCC.
    static func coarseTranslation(cur: GrayImage, ref: GrayImage, h: Mat3, radius: Int) -> Vec2? {
        guard let r = coarseTranslationScored(cur: cur, ref: ref, h: h, radius: radius), r.1 > 0.3 else { return nil }
        return r.0
    }

    /// Same as `coarseTranslation`, also returning the NCC score.
    static func coarseTranslationScored(cur: GrayImage, ref: GrayImage, h: Mat3, radius: Int) -> (Vec2, Double)? {
        var pts = [(Int, Int, Float)]()   // rounded ref position + cur value
        let m = 2
        for y in stride(from: m, to: cur.height - m, by: 1) {
            for x in stride(from: m, to: cur.width - m, by: 1) {
                let v = cur.at(x, y)
                if v < 0 { continue }
                let q = H3.apply(h, Vec2(Double(x), Double(y)))
                pts.append((Int(q.x.rounded()), Int(q.y.rounded()), v))
            }
        }
        guard pts.count > 100 else { return nil }
        var best = -2.0
        var bestT = Vec2(0, 0)
        for ty in -radius...radius {
            for tx in -radius...radius {
                var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
                var n = 0
                for (qx, qy, a) in pts {
                    let rx = qx + tx, ry = qy + ty
                    if rx < 0 || ry < 0 || rx >= ref.width || ry >= ref.height { continue }
                    let b = ref.pixels[ry * ref.width + rx]
                    if b < 0 { continue }
                    let ad = Double(a), bd = Double(b)
                    sa += ad; sb += bd; saa += ad * ad; sbb += bd * bd; sab += ad * bd
                    n += 1
                }
                if n < pts.count / 3 { continue }
                let nn = Double(n)
                let cov = sab - sa * sb / nn
                let va = saa - sa * sa / nn, vb = sbb - sb * sb / nn
                if va <= 1e-9 || vb <= 1e-9 { continue }
                let ncc = cov / sqrt(va * vb)
                if ncc > best { best = ncc; bestT = Vec2(Double(tx), Double(ty)) }
            }
        }
        return best > -1 ? (bestT, best) : nil
    }

    /// One strong corner (Shi-Tomasi score) per grid cell.
    static func features(_ img: GrayImage, gridX: Int, gridY: Int, margin: Int) -> [SIMD2<Int>] {
        var out = [SIMD2<Int>]()
        let w = img.width, hgt = img.height
        let cw = Double(w - 2 * margin) / Double(gridX)
        let ch = Double(hgt - 2 * margin) / Double(gridY)
        guard cw > 4, ch > 4 else { return out }
        let p = img.pixels
        for gy in 0..<gridY {
            for gx in 0..<gridX {
                let x0 = margin + Int(Double(gx) * cw), x1 = margin + Int(Double(gx + 1) * cw)
                let y0 = margin + Int(Double(gy) * ch), y1 = margin + Int(Double(gy + 1) * ch)
                var bestScore: Float = 0.0004
                var bestP: SIMD2<Int>? = nil
                var y = y0 + 1
                while y < y1 - 1 {
                    var x = x0 + 1
                    while x < x1 - 1 {
                        var a: Float = 0, b: Float = 0, c: Float = 0
                        var ok = true
                        for dy in -2...2 {
                            let row = (y + dy) * w
                            for dx in -2...2 {
                                let i = row + x + dx
                                let l = p[i - 1], r = p[i + 1], u = p[i - w], d = p[i + w]
                                if l < 0 || r < 0 || u < 0 || d < 0 { ok = false; break }
                                let ix = (r - l) * 0.5, iy = (d - u) * 0.5
                                a += ix * ix; b += ix * iy; c += iy * iy
                            }
                            if !ok { break }
                        }
                        if ok {
                            let tr = (a + c) * 0.5
                            let det = sqrt(max(0, (a - c) * (a - c) * 0.25 + b * b))
                            let score = tr - det
                            if score > bestScore { bestScore = score; bestP = SIMD2(x, y) }
                        }
                        x += 3
                    }
                    y += 3
                }
                if let bp = bestP { out.append(bp) }
            }
        }
        return out
    }

    /// Guided NCC patch matching around h(feature). Returns (cur point, ref point) pairs.
    static func match(cur: GrayImage, ref: GrayImage, h: Mat3, features: [SIMD2<Int>],
                      patchRadius r: Int, searchRadius s: Int) -> [(Vec2, Vec2)] {
        var out = [(Vec2, Vec2)]()
        let side = 2 * r + 1
        let np = side * side
        var patch = [Float](repeating: 0, count: np)
        let ws = 2 * s + 1
        var scores = [Float](repeating: -2, count: ws * ws)
        for f in features {
            let q = H3.apply(h, Vec2(Double(f.x), Double(f.y)))
            guard q.x.isFinite, q.y.isFinite else { continue }
            let qx = Int(q.x.rounded()), qy = Int(q.y.rounded())
            if qx - s - r < 0 || qy - s - r < 0 || qx + s + r >= ref.width || qy + s + r >= ref.height { continue }
            // Current patch stats.
            var k = 0
            var sum: Float = 0, sum2: Float = 0
            var valid = true
            for dy in -r...r {
                for dx in -r...r {
                    let v = cur.at(f.x + dx, f.y + dy)
                    if v < 0 { valid = false }
                    patch[k] = v; sum += v; sum2 += v * v; k += 1
                }
            }
            if !valid { continue }
            let mean = sum / Float(np)
            let varA = sum2 / Float(np) - mean * mean
            if varA < 0.0004 { continue }
            for i in 0..<np { patch[i] -= mean }
            let sdA = sqrt(varA)
            var best: Float = -2
            var bi = 0, bj = 0
            for oy in -s...s {
                for ox in -s...s {
                    var sb: Float = 0, sbb: Float = 0, sab: Float = 0
                    var kk = 0
                    var ok = true
                    for dy in -r...r {
                        let row = (qy + oy + dy) * ref.width + qx + ox
                        for dx in -r...r {
                            let b = ref.pixels[row + dx]
                            if b < 0 { ok = false }
                            sb += b; sbb += b * b; sab += patch[kk] * b
                            kk += 1
                        }
                    }
                    var ncc: Float = -2
                    if ok {
                        let mb = sb / Float(np)
                        let vb = sbb / Float(np) - mb * mb
                        if vb > 1e-6 { ncc = (sab / Float(np)) / (sdA * sqrt(vb)) }
                    }
                    scores[(oy + s) * ws + ox + s] = ncc
                    if ncc > best { best = ncc; bi = ox; bj = oy }
                }
            }
            if best < 0.6 { continue }
            // Ambiguity check: another peak away from the best one.
            var second: Float = -2
            for oy in -s...s {
                for ox in -s...s where abs(ox - bi) > 1 || abs(oy - bj) > 1 {
                    second = max(second, scores[(oy + s) * ws + ox + s])
                }
            }
            if second > best - 0.02 { continue }
            // Sub-pixel parabola fit.
            var sx = 0.0, sy = 0.0
            if bi > -s && bi < s {
                let l = scores[(bj + s) * ws + bi + s - 1], c = best, rr = scores[(bj + s) * ws + bi + s + 1]
                let den = Double(l - 2 * c + rr)
                if den < -1e-6 { sx = max(-0.5, min(0.5, 0.5 * Double(l - rr) / den)) }
            }
            if bj > -s && bj < s {
                let u = scores[(bj + s - 1) * ws + bi + s], c = best, d = scores[(bj + s + 1) * ws + bi + s]
                let den = Double(u - 2 * c + d)
                if den < -1e-6 { sy = max(-0.5, min(0.5, 0.5 * Double(u - d) / den)) }
            }
            out.append((Vec2(Double(f.x), Double(f.y)),
                        Vec2(Double(qx + bi) + sx, Double(qy + bj) + sy)))
        }
        return out
    }
}

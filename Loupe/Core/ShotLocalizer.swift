import Foundation
import simd

/// Places a close-up photo (or a live preview frame) on the page by registering it
/// directly against the flattened overview photo. Every shot is located on its own,
/// so one bad frame never breaks the next one (unlike continuous sweep tracking).
final class ShotLocalizer {
    struct Fix {
        var h: Mat3          // frame px -> canvas px
        var inliers: Int
        var gain: Double     // overview brightness / frame brightness
    }

    let overview: GrayImage
    let canvasWidth: Double
    let canvasHeight: Double
    let overviewPerCanvas: Double

    init(overview: GrayImage, canvasWidth: Double, canvasHeight: Double) {
        self.overview = overview
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        overviewPerCanvas = Double(overview.width) / canvasWidth
    }

    /// Candidate poses: frame centered on `center`, `scale` canvas px per frame px, small rotations.
    static func guesses(center: Vec2, frameWidth: Int, frameHeight: Int, scales: [Double],
                        rotations: [Double] = [0]) -> [Mat3] {
        var out = [Mat3]()
        let toCenter = H3.translation(-Double(frameWidth) / 2, -Double(frameHeight) / 2)
        for s in scales {
            for a in rotations {
                let rot = Mat3(rows: [SIMD3(cos(a), -sin(a), 0), SIMD3(sin(a), cos(a), 0), SIMD3(0, 0, 1)])
                out.append(H3.translation(center.x, center.y) * H3.scale(s) * rot * toCenter)
            }
        }
        return out
    }

    /// Global search: ranks the guesses by a cheap whole-frame match on a tiny pyramid level,
    /// then fully registers the best few. `searchFraction` = how far off (fraction of frame width) the guess may be.
    func locate(_ frame: GrayImage, guesses: [Mat3], searchFraction: Double = 0.4, keep: Int = 3) -> Fix? {
        let levels = 5
        let framePyr = frame.pyramid(levels: levels)
        let top = levels - 1
        let radius = max(2, Int((Double(framePyr[top].width) * searchFraction).rounded()))
        var ranked = [(Double, Mat3, Prepared)]()
        for g in guesses {
            guard let p = prepare(framePyr: framePyr, predicted: g, levels: levels),
                  let (t, score) = Registration.coarseTranslationScored(cur: p.cur[top], ref: p.ref[top],
                                                                         h: H3.identity, radius: radius)
            else { continue }
            let s = pow(2.0, Double(top))
            ranked.append((score, H3.translation(t.x * s, t.y * s), p))
        }
        ranked.sort { $0.0 > $1.0 }
        var best: Fix? = nil
        for (_, t0, p) in ranked.prefix(keep) {
            guard let res = Registration.register(cur: p.cur, ref: p.ref, initial: t0, coarseRadius: 2),
                  sane(res.h, frame: frame, maxShift: Double(frame.width) * (searchFraction + 0.15)) else { continue }
            if res.inliers > (best?.inliers ?? 0) {
                best = Fix(h: p.predicted * res.h, inliers: res.inliers, gain: p.gain)
            }
        }
        return best
    }

    /// Precise placement of an already roughly located frame (small search only).
    func refine(_ frame: GrayImage, guess: Mat3) -> Fix? {
        guard let p = prepare(framePyr: frame.pyramid(levels: Registration.levels), predicted: guess,
                              levels: Registration.levels),
              let res = Registration.register(cur: p.cur, ref: p.ref, initial: H3.identity, coarseRadius: 2),
              sane(res.h, frame: frame, maxShift: 60) else { return nil }
        return Fix(h: p.predicted * res.h, inliers: res.inliers, gain: p.gain)
    }

    struct Prepared {
        var cur: [GrayImage]
        var ref: [GrayImage]
        var predicted: Mat3
        var gain: Double
    }

    /// Renders the overview into the predicted frame geometry, and blurs the frame to the same detail.
    private func prepare(framePyr: [GrayImage], predicted: Mat3, levels: Int) -> Prepared? {
        let frame = framePyr[0]
        let c = Vec2(Double(frame.width) / 2, Double(frame.height) / 2)
        let k = overviewPerCanvas * H3.localScale(predicted, at: c)   // overview px per frame px
        guard k.isFinite, k > 0.02 else { return nil }
        var ref = GrayImage(width: frame.width, height: frame.height, fill: -1)
        let hm = H3.scale(overviewPerCanvas) * predicted
        var valid = 0
        var sumRef = 0.0, sumCur = 0.0
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let v = hm * SIMD3(Double(x), Double(y), 1)
                let g = overview.bilinear(v.x / v.z, v.y / v.z)
                ref.pixels[y * frame.width + x] = g
                if g >= 0 {
                    valid += 1
                    sumRef += Double(g)
                    sumCur += Double(frame.pixels[y * frame.width + x])
                }
            }
        }
        guard valid > frame.width * frame.height / 4 else { return nil }
        var cur = framePyr
        if k < 0.8 {
            let r = max(1, Int(((1 / k) - 1) / 2))
            cur = frame.boxBlurred(radius: r).boxBlurred(radius: r).pyramid(levels: levels)
        }
        return Prepared(cur: cur, ref: ref.pyramid(levels: levels), predicted: predicted,
                        gain: sumCur > 0 ? sumRef / sumCur : 1)
    }

    private func sane(_ h: Mat3, frame: GrayImage, maxShift: Double) -> Bool {
        let w = Double(frame.width), hh = Double(frame.height)
        let cs = [Vec2(0, 0), Vec2(w, 0), Vec2(w, hh), Vec2(0, hh)]
        let m = cs.map { H3.apply(h, $0) }
        for (a, b) in zip(cs, m) where !(simd_length(a - b) < maxShift) { return false }
        let ratio = area(m) / area(cs)
        return ratio > 0.7 && ratio < 1.4
    }

    private func area(_ q: [Vec2]) -> Double {
        var a = 0.0
        for i in 0..<q.count {
            let p = q[i], n = q[(i + 1) % q.count]
            a += p.x * n.y - n.x * p.y
        }
        return abs(a) / 2
    }
}

/// Grid of close-up shots over the page.
struct ShotPlan {
    var cols: Int
    var rows: Int
    var overlap = 0.25
    var canvasWidth: Double
    var canvasHeight: Double

    var count: Int { cols * rows }

    func tile(_ i: Int) -> CGRect {
        let w = canvasWidth / Double(cols), h = canvasHeight / Double(rows)
        return CGRect(x: Double(i % cols) * w, y: Double(i / cols) * h, width: w, height: h)
    }

    func center(_ i: Int) -> Vec2 {
        let r = tile(i)
        return Vec2(Double(r.midX), Double(r.midY))
    }

    /// Canvas px per frame px when a portrait frame (fw x fh) frames the tile with overlap.
    func idealScale(frameWidth fw: Int, frameHeight fh: Int) -> Double {
        let r = tile(0)
        return max(Double(r.width) * (1 + overlap) / Double(fw), Double(r.height) * (1 + overlap) / Double(fh))
    }

    /// Order: row by row, left to right.
    func label(_ i: Int) -> String {
        let r = i / cols, c = i % cols
        let rowName = rows == 1 ? "" : (r == 0 ? "top" : (r == rows - 1 ? "bottom" : "middle"))
        let colName = cols == 1 ? "" : (c == 0 ? "left" : (c == cols - 1 ? "right" : "center"))
        let parts = [rowName, colName].filter { !$0.isEmpty }
        return parts.isEmpty ? "whole page" : parts.joined(separator: " ")
    }
}

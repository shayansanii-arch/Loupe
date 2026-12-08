import Foundation
import simd

/// Tracks close-up camera frames on the page canvas.
///
/// The canvas is the flattened page at output resolution (pixels, top-left origin).
/// The overview photo (rectified) is the geometric reference: each frame is chained to the
/// previous one, and regularly re-anchored against the overview to stop drift.
final class SweepTracker {
    struct Config {
        var canvasWidth: Int
        var canvasHeight: Int
        var canvasDPI: Double
        var targetDPI: Double
        /// Full-resolution frame pixels per tracking pixel.
        var trackingFactor: Int
        var anchorEvery = 6
    }

    enum State: Equatable { case searching, tracking, lost }

    enum Hint: Equatable {
        case findPage, comeCloser, slowDown, holdSteady, lost, good, done
    }

    struct FrameInfo {
        var state: State
        var quad: [Vec2]          // frame corners on canvas (TL, TR, BR, BL), canvas px
        var dpi: Double           // full-res frame pixels per page inch
        var motion: Double        // tracking px moved since last frame
        var sharpness: Double
        var newCoverage: Double   // fraction of the frame that adds new coverage
        var hint: Hint
        var keep: Bool            // caller should store this frame as a keyframe
        var frameToCanvas: Mat3   // tracking px -> canvas px
        var anchored: Bool
    }

    let config: Config
    let overview: GrayImage            // rectified overview, gray
    let overviewPerCanvas: Double      // overview px per canvas px
    private let overviewPyramidCache: [GrayImage]

    private(set) var state: State = .searching
    private var prevPyr: [GrayImage]?
    private var hPrev = H3.identity       // prev tracking px -> canvas
    private var lastRel = H3.identity     // cur -> prev (last estimate)
    private var framesSinceAnchor = 0
    private var lostCount = 0
    private var recentSharpness: [Double] = []

    // Coverage grid over the canvas.
    let gridW: Int, gridH: Int
    /// Best dpi captured so far for each cell (0 = nothing).
    private(set) var grid: [Double]
    private var framesSinceKeep = 0

    init(config: Config, overview: GrayImage) {
        self.config = config
        self.overview = overview
        self.overviewPerCanvas = Double(overview.width) / Double(config.canvasWidth)
        self.overviewPyramidCache = []
        gridW = 48
        gridH = max(8, Int((48.0 * Double(config.canvasHeight) / Double(config.canvasWidth)).rounded()))
        grid = [Double](repeating: 0, count: gridW * gridH)
    }

    /// Fraction of the page captured at (close to) the target resolution.
    var coverage: Double {
        let t = 0.85 * config.targetDPI
        return Double(grid.filter { $0 >= t }.count) / Double(grid.count)
    }

    /// Per-cell coverage level 0...1 (for the live map).
    func coverageLevels() -> [Double] { grid.map { min(1, $0 / (0.85 * config.targetDPI)) } }

    var needsDetection: Bool { state != .tracking }

    func reset() {
        state = .searching
        prevPyr = nil
        lostCount = 0
    }

    /// - Parameter pageQuad: page corners detected in this frame (tracking px, TL TR BR BL), if any.
    func process(_ frame: GrayImage, pageQuad: [Vec2]?) -> FrameInfo {
        let pyr = frame.pyramid(levels: Registration.levels)
        let sharp = pyr[1].sharpness()
        var motion = 0.0
        var anchored = false

        switch state {
        case .searching, .lost:
            var h: Mat3? = nil
            if state == .lost, let a = anchor(pyr: pyr, predicted: hPrev, coarseRadius: 10) {
                h = a
            }
            if h == nil, let q = pageQuad, quadArea(q) > 0.15 * Double(frame.width * frame.height) {
                let cw = Double(config.canvasWidth), ch = Double(config.canvasHeight)
                if let hq = H3.fit(q, [Vec2(0, 0), Vec2(cw, 0), Vec2(cw, ch), Vec2(0, ch)]) {
                    h = anchor(pyr: pyr, predicted: hq, coarseRadius: 3) ?? hq
                }
            }
            guard let found = h else {
                prevPyr = pyr
                return info(frame: frame, h: hPrev, motion: 0, sharp: sharp, keep: false, anchored: false,
                            hint: state == .lost ? .lost : .findPage)
            }
            hPrev = found
            lastRel = H3.identity
            state = .tracking
            lostCount = 0
            framesSinceAnchor = 0
            anchored = true

        case .tracking:
            guard let prev = prevPyr else { state = .searching; return process(frame, pageQuad: pageQuad) }
            var rel = Registration.register(cur: pyr, ref: prev, initial: lastRel, coarseRadius: 6)?.h
            if rel == nil {
                rel = Registration.register(cur: pyr, ref: prev, initial: H3.identity, coarseRadius: 10)?.h
            }
            if let r = rel, plausible(r, w: frame.width, h: frame.height) {
                motion = simd_length(H3.apply(r, center(frame)) - center(frame))
                lastRel = r
                hPrev = hPrev * r
                lostCount = 0
                framesSinceAnchor += 1
            } else if let a = anchor(pyr: pyr, predicted: hPrev * lastRel, coarseRadius: 8) {
                hPrev = a
                anchored = true
                framesSinceAnchor = 0
                lostCount = 0
            } else {
                lostCount += 1
                if lostCount >= 3 { state = .lost }
                prevPyr = pyr
                return info(frame: frame, h: hPrev, motion: 0, sharp: sharp, keep: false, anchored: false,
                            hint: .lost)
            }
        }

        // Periodic drift correction against the overview.
        if !anchored && framesSinceAnchor >= config.anchorEvery {
            if let a = anchor(pyr: pyr, predicted: hPrev, coarseRadius: 2) {
                hPrev = a
                anchored = true
            }
            framesSinceAnchor = 0
        }
        prevPyr = pyr

        recentSharpness.append(sharp)
        if recentSharpness.count > 12 { recentSharpness.removeFirst() }
        let sharpOK = sharp >= 0.85 * (recentSharpness.max() ?? sharp)

        var result = info(frame: frame, h: hPrev, motion: motion, sharp: sharp, keep: false,
                          anchored: anchored, hint: .good)
        let dpiOK = result.dpi >= 0.6 * config.targetDPI
        framesSinceKeep += 1
        let enoughNew = result.newCoverage >= 0.25 || (result.newCoverage >= 0.1 && framesSinceKeep >= 15)
        if result.dpi < 0.85 * config.targetDPI { result.hint = .comeCloser }
        else if motion > 14 { result.hint = .slowDown }
        else if !sharpOK { result.hint = .holdSteady }
        if coverage > 0.97 { result.hint = .done }

        if dpiOK && enoughNew && motion <= 14 && sharpOK {
            // Make sure the pose is fresh before keeping a frame.
            if !anchored, let a = anchor(pyr: pyr, predicted: hPrev, coarseRadius: 2) {
                hPrev = a
                anchored = true
                framesSinceAnchor = 0
            }
            if anchored || framesSinceAnchor <= 2 {
                result = info(frame: frame, h: hPrev, motion: motion, sharp: sharp, keep: true,
                              anchored: anchored, hint: result.hint)
                markCoverage(frame: frame, h: hPrev, dpi: result.dpi)
                framesSinceKeep = 0
            }
        }
        return result
    }

    // MARK: - Overview anchoring

    /// Registers the frame against the overview rendered in the frame's predicted geometry.
    private func anchor(pyr: [GrayImage], predicted: Mat3, coarseRadius: Int) -> Mat3? {
        let frame = pyr[0]
        let c = center(frame)
        let k = overviewPerCanvas * H3.localScale(predicted, at: c)   // overview px per tracking px
        guard k.isFinite, k > 0.02 else { return nil }
        // Render the overview into frame geometry.
        var ref = GrayImage(width: frame.width, height: frame.height, fill: -1)
        let s = overviewPerCanvas
        let hm = H3.scale(s) * predicted
        var valid = 0
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let v = hm * SIMD3(Double(x), Double(y), 1)
                let g = overview.bilinear(v.x / v.z, v.y / v.z)
                ref.pixels[y * frame.width + x] = g
                if g >= 0 { valid += 1 }
            }
        }
        guard valid > frame.width * frame.height / 3 else { return nil }
        // Blur the (sharper) frame to the overview's level of detail.
        var curPyr = pyr
        if k < 0.8 {
            let r = max(1, Int(((1 / k) - 1) / 2))
            curPyr = frame.boxBlurred(radius: r).boxBlurred(radius: r).pyramid(levels: Registration.levels)
        }
        let refPyr = ref.pyramid(levels: Registration.levels)
        guard let res = Registration.register(cur: curPyr, ref: refPyr, initial: H3.identity, coarseRadius: coarseRadius),
              plausible(res.h, w: frame.width, h: frame.height, maxShift: 80) else { return nil }
        return predicted * res.h
    }

    // MARK: - Helpers

    private func center(_ f: GrayImage) -> Vec2 { Vec2(Double(f.width) / 2, Double(f.height) / 2) }

    private func corners(_ f: GrayImage, inset: Double = 0) -> [Vec2] {
        let w = Double(f.width), h = Double(f.height)
        let ix = w * inset, iy = h * inset
        return [Vec2(ix, iy), Vec2(w - ix, iy), Vec2(w - ix, h - iy), Vec2(ix, h - iy)]
    }

    private func plausible(_ r: Mat3, w: Int, h: Int, maxShift: Double = 160) -> Bool {
        let f = GrayImage(width: w, height: h, pixels: [])
        let cs = corners(f)
        let mapped = cs.map { H3.apply(r, $0) }
        for (a, b) in zip(cs, mapped) where !(simd_length(a - b) < maxShift) { return false }
        let ratio = quadArea(mapped) / quadArea(cs)
        return ratio > 0.75 && ratio < 1.33
    }

    private func quadArea(_ q: [Vec2]) -> Double {
        var a = 0.0
        for i in 0..<q.count {
            let p = q[i], n = q[(i + 1) % q.count]
            a += p.x * n.y - n.x * p.y
        }
        return abs(a) / 2
    }

    private func info(frame: GrayImage, h: Mat3, motion: Double, sharp: Double, keep: Bool,
                      anchored: Bool, hint: Hint) -> FrameInfo {
        let quad = corners(frame).map { H3.apply(h, $0) }
        let canvasPerTracking = H3.localScale(h, at: center(frame))
        let dpi = canvasPerTracking > 0
            ? Double(config.trackingFactor) / canvasPerTracking * config.canvasDPI : 0
        let newCov = state == .tracking ? newCoverageFraction(frame: frame, h: h, dpi: dpi) : 0
        return FrameInfo(state: state, quad: quad, dpi: dpi, motion: motion, sharpness: sharp,
                         newCoverage: newCov, hint: hint, keep: keep, frameToCanvas: h, anchored: anchored)
    }

    /// Cells of the coverage grid whose centers fall inside the inner part of the frame.
    private func cells(frame: GrayImage, h: Mat3) -> [Int] {
        guard let inv = Optional(h.inverse) else { return [] }
        let cw = Double(config.canvasWidth) / Double(gridW), ch = Double(config.canvasHeight) / Double(gridH)
        let fw = Double(frame.width), fh = Double(frame.height)
        let inset = 0.12
        var out = [Int]()
        // Bounding box of the frame on the canvas.
        let q = corners(frame).map { H3.apply(h, $0) }
        let minX = max(0, Int((q.map { $0.x }.min()! / cw).rounded(.down)))
        let maxX = min(gridW - 1, Int((q.map { $0.x }.max()! / cw).rounded(.up)))
        let minY = max(0, Int((q.map { $0.y }.min()! / ch).rounded(.down)))
        let maxY = min(gridH - 1, Int((q.map { $0.y }.max()! / ch).rounded(.up)))
        guard minX <= maxX, minY <= maxY else { return [] }
        for gy in minY...maxY {
            for gx in minX...maxX {
                let p = H3.apply(inv, Vec2((Double(gx) + 0.5) * cw, (Double(gy) + 0.5) * ch))
                if p.x > fw * inset && p.x < fw * (1 - inset) && p.y > fh * inset && p.y < fh * (1 - inset) {
                    out.append(gy * gridW + gx)
                }
            }
        }
        return out
    }

    /// Fraction of the frame where it would clearly improve the resolution captured so far.
    private func newCoverageFraction(frame: GrayImage, h: Mat3, dpi: Double) -> Double {
        let c = cells(frame: frame, h: h)
        guard !c.isEmpty else { return 0 }
        let limit = min(dpi, config.targetDPI) / 1.15
        return Double(c.filter { grid[$0] < limit }.count) / Double(c.count)
    }

    private func markCoverage(frame: GrayImage, h: Mat3, dpi: Double) {
        for i in cells(frame: frame, h: h) { grid[i] = max(grid[i], dpi) }
    }
}

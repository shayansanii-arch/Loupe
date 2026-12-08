import Foundation
import CoreImage
import CoreVideo
import simd

/// Live guidance for the multi-shot scan. Runs on the camera's video queue, a few times per second:
/// locates the preview frame on the page and says where to move. Every frame is located on its own.
final class ShotEngine {
    var onUpdate: ((ShotLive) -> Void)?
    var onAutoCapture: (() -> Void)?

    let localizer: ShotLocalizer
    let plan: ShotPlan
    var target = 0
    var autoCapture = true
    var paused = false

    private let lock = NSLock()
    private var lastRun = Date.distantPast
    private var lastFix: (h: Mat3, w: Int, time: Date)?
    private var steadyCount = 0
    private var lastCenter: Vec2?
    private var lastFrameTime = Date()
    private var fps = 0.0

    init(localizer: ShotLocalizer, plan: ShotPlan) {
        self.localizer = localizer
        self.plan = plan
    }

    /// Last live pose (frame px of a `width`-wide tracking image -> canvas), if fresh.
    func recentFix() -> (h: Mat3, w: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let f = lastFix, Date().timeIntervalSince(f.time) < 1.5 else { return nil }
        return (f.h, f.w)
    }

    func resetSteady() {
        lock.lock(); steadyCount = 0; lastCenter = nil; lock.unlock()
    }

    func handle(_ pb: CVPixelBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastRun) > 0.15 else { return }
        lock.lock()
        let isPaused = paused
        let t = target
        let prev = lastFix
        lock.unlock()
        if isPaused { return }
        lastRun = now
        fps = 0.8 * fps + 0.2 / max(0.01, now.timeIntervalSince(lastFrameTime))
        lastFrameTime = now

        let w = CVPixelBufferGetWidth(pb)
        let factor = max(1, w / 360)
        let frame = GrayImage.fromLuma(pb, factor: factor)
        let fw = frame.width, fh = frame.height

        var guesses = [Mat3]()
        if let p = prev, now.timeIntervalSince(p.time) < 1.0, p.w == fw { guesses.append(p.h) }
        let s0 = plan.idealScale(frameWidth: fw, frameHeight: fh)
        guesses += ShotLocalizer.guesses(center: plan.center(t), frameWidth: fw, frameHeight: fh,
                                         scales: [1.0, 0.8, 1.25, 1.55].map { $0 * s0 })
        let fix = localizer.locate(frame, guesses: guesses, searchFraction: 0.45, keep: 2)

        var live = ShotLive()
        live.fps = fps
        guard let f = fix else {
            lock.lock(); lastFix = nil; steadyCount = 0; lastCenter = nil; lock.unlock()
            live.hint = "Point at the highlighted part of the page"
            live.hintIcon = "viewfinder"
            DispatchQueue.main.async { self.onUpdate?(live) }
            return
        }
        let corners = [Vec2(0, 0), Vec2(Double(fw), 0), Vec2(Double(fw), Double(fh)), Vec2(0, Double(fh))]
        live.located = true
        live.quad = corners.map { H3.apply(f.h, $0) }.map {
            CGPoint(x: $0.x / localizer.canvasWidth, y: $0.y / localizer.canvasHeight)
        }

        // Where is the target tile in the frame?
        let inv = f.h.inverse
        let tile = plan.tile(t)
        let tc = [Vec2(Double(tile.minX), Double(tile.minY)), Vec2(Double(tile.maxX), Double(tile.minY)),
                  Vec2(Double(tile.maxX), Double(tile.maxY)), Vec2(Double(tile.minX), Double(tile.maxY))]
            .map { H3.apply(inv, $0) }
        let mx = Double(fw) * 0.03, my = Double(fh) * 0.03
        let inside = tc.allSatisfy { $0.x > mx && $0.x < Double(fw) - mx && $0.y > my && $0.y < Double(fh) - my }
        let tileW = tc.map { $0.x }.max()! - tc.map { $0.x }.min()!
        let tileH = tc.map { $0.y }.max()! - tc.map { $0.y }.min()!
        let fill = max(tileW / Double(fw), tileH / Double(fh))   // how much of the frame the tile takes
        let tCenter = tc.reduce(Vec2(0, 0), +) / 4
        let d = tCenter - Vec2(Double(fw) / 2, Double(fh) / 2)

        if inside && fill > 0.5 {
            live.aligned = true
            live.hint = autoCapture ? "Hold still…" : "Good · take the photo"
            live.hintIcon = "checkmark.circle.fill"
        } else if fill >= 0.94 || (!inside && fill > 0.8 && abs(d.x) < Double(fw) * 0.08 && abs(d.y) < Double(fh) * 0.08) {
            live.hint = "Move back a little"
            live.hintIcon = "arrow.up.left.and.arrow.down.right"
        } else if inside && fill <= 0.5 {
            live.hint = "Move closer"
            live.hintIcon = "arrow.down.right.and.arrow.up.left"
        } else if abs(d.x) / Double(fw) > abs(d.y) / Double(fh) {
            live.hint = d.x > 0 ? "Move right" : "Move left"
            live.hintIcon = d.x > 0 ? "arrow.right" : "arrow.left"
        } else {
            live.hint = d.y > 0 ? "Move down" : "Move up"
            live.hintIcon = d.y > 0 ? "arrow.down" : "arrow.up"
        }

        var fire = false
        lock.lock()
        lastFix = (f.h, fw, now)
        let c = H3.apply(f.h, Vec2(Double(fw) / 2, Double(fh) / 2))
        if live.aligned, let lc = lastCenter, simd_length(c - lc) < Double(tile.width) * 0.03 {
            steadyCount += 1
        } else {
            steadyCount = 0
        }
        lastCenter = c
        if live.aligned && autoCapture && steadyCount >= 2 {
            steadyCount = 0
            paused = true
            fire = true
        }
        lock.unlock()

        DispatchQueue.main.async {
            self.onUpdate?(live)
            if fire { self.onAutoCapture?() }
        }
    }

    func setTarget(_ i: Int) {
        lock.lock(); target = i; steadyCount = 0; lastCenter = nil; lock.unlock()
    }

    func setPaused(_ p: Bool) {
        lock.lock(); paused = p; steadyCount = 0; lastCenter = nil; lock.unlock()
    }
}

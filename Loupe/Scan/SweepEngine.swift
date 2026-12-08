import Foundation
import CoreImage
import CoreVideo
import simd

/// Runs on the camera's video queue: tracks frames and stores keyframes.
final class SweepEngine {
    var onUpdate: ((SweepLive) -> Void)?
    var onTrackingStarted: (() -> Void)?

    private let overview: GrayImage
    private let canvasSize: CGSize
    private let canvasDPI: Double
    private let targetDPI: Double
    private var tracker: SweepTracker?
    private var factor = 4
    private var frameCount = 0
    private var lastUpdate = Date.distantPast
    private var lastFrameTime = Date()
    private var fps = 0.0
    private var startedTracking = false
    private var finished = false
    private var keyframes: [Keyframe] = []
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let dir: URL
    private let lock = NSLock()

    init(overview: GrayImage, canvasSize: CGSize, canvasDPI: Double, targetDPI: Double) {
        self.overview = overview
        self.canvasSize = canvasSize
        self.canvasDPI = canvasDPI
        self.targetDPI = targetDPI
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Called on the video queue.
    func handle(_ pb: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        if finished { return }
        let w = CVPixelBufferGetWidth(pb)
        if tracker == nil {
            // ~540 px wide tracking image whatever the video size is.
            factor = max(1, w / 540)
            let cfg = SweepTracker.Config(canvasWidth: Int(canvasSize.width), canvasHeight: Int(canvasSize.height),
                                          canvasDPI: canvasDPI, targetDPI: targetDPI, trackingFactor: factor)
            tracker = SweepTracker(config: cfg, overview: overview)
        }
        guard let tracker else { return }
        frameCount += 1
        let now = Date()
        fps = 0.9 * fps + 0.1 / max(0.001, now.timeIntervalSince(lastFrameTime))
        lastFrameTime = now

        let gray = GrayImage.fromLuma(pb, factor: factor)
        var quad: [Vec2]? = nil
        if tracker.needsDetection && frameCount % 2 == 0, let q = PageDetector.detect(in: pb) {
            quad = q.map { $0 / Double(factor) }
        }
        let info = tracker.process(gray, pageQuad: quad)

        if info.state == .tracking && !startedTracking {
            startedTracking = true
            DispatchQueue.main.async { self.onTrackingStarted?() }
        }

        if info.keep {
            let url = dir.appendingPathComponent("kf\(keyframes.count).jpg")
            let img = CIImage(cvPixelBuffer: pb)
            if let cs = CGColorSpace(name: CGColorSpace.sRGB),
               (try? ci.writeJPEGRepresentation(of: img, to: url, colorSpace: cs,
                                                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])) != nil {
                keyframes.append(Keyframe(url: url,
                                          size: CGSize(width: w, height: CVPixelBufferGetHeight(pb)),
                                          frameToCanvas: info.frameToCanvas * H3.scale(1 / Double(factor)),
                                          sharpness: info.sharpness, dpi: info.dpi))
            }
        }

        if now.timeIntervalSince(lastUpdate) > 0.08 || info.keep {
            lastUpdate = now
            var live = SweepLive()
            live.state = info.state
            live.hint = info.hint
            live.dpi = info.state == .tracking ? info.dpi : 0
            live.coverage = tracker.coverage
            live.keyframes = keyframes.count
            live.quad = info.state == .tracking
                ? info.quad.map { CGPoint(x: $0.x / canvasSize.width, y: $0.y / canvasSize.height) } : []
            live.levels = tracker.coverageLevels()
            live.gridW = tracker.gridW
            live.gridH = tracker.gridH
            live.fps = fps
            DispatchQueue.main.async { self.onUpdate?(live) }
        }
    }

    func finish() async -> [Keyframe] {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                self.lock.lock()
                self.finished = true
                let k = self.keyframes
                self.lock.unlock()
                cont.resume(returning: k)
            }
        }
    }

    func cleanup() {
        lock.lock()
        finished = true
        lock.unlock()
        try? FileManager.default.removeItem(at: dir)
    }
}

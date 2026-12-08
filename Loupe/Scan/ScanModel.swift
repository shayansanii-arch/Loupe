import SwiftUI
import CoreImage
import Observation

enum PaperSize: String, CaseIterable, Identifiable {
    case a4 = "A4", letter = "Letter", a5 = "A5", a3 = "A3", photo4x6 = "4×6 in"
    var id: String { rawValue }
    /// Width x height in inches (portrait).
    var inches: CGSize {
        switch self {
        case .a4: return CGSize(width: 8.27, height: 11.69)
        case .letter: return CGSize(width: 8.5, height: 11)
        case .a5: return CGSize(width: 5.83, height: 8.27)
        case .a3: return CGSize(width: 11.69, height: 16.54)
        case .photo4x6: return CGSize(width: 4, height: 6)
        }
    }
}

enum ScanMode: String, CaseIterable, Identifiable {
    case document = "Document"
    case texture = "Texture"
    var id: String { rawValue }
    var targetDPI: Double { self == .document ? 600 : 1200 }
    var lens: CameraController.Lens { self == .document ? .wide : .ultraWide }
    var subtitle: String {
        self == .document
            ? "~600 dpi, sharp text. Main (1×) camera, 8–15 cm from the page."
            : "1200+ dpi goal, paper texture. Ultra-wide macro, 2–5 cm from the page. Best on small paper."
    }
}

enum ScanStep: Equatable {
    case setup, overview, corners, overviewReview, sweep, stitching, result
}

/// Live state shown during the sweep.
struct SweepLive {
    var state: SweepTracker.State = .searching
    var hint: SweepTracker.Hint = .findPage
    var dpi: Double = 0
    var coverage: Double = 0
    var keyframes: Int = 0
    var quad: [CGPoint] = []          // current frame on the page, normalized 0...1
    var levels: [Double] = []         // coverage grid levels
    var gridW = 1, gridH = 1
    var fps: Double = 0
}

struct ScanResult {
    var single: CGImage           // overview photo, flattened (the "one photo" baseline)
    var stitched: CGImage         // Sweep Scan output, canvas size
    var singleDPI: Double
    var canvasDPI: Double
    var sweepDPI: Double          // median keyframe dpi
    var coverage: Double
    var keyframes: Int
    var stitchedURL: URL
    var singleURL: URL
}

@MainActor
@Observable
final class ScanModel {
    var step: ScanStep = .setup
    var paper: PaperSize = .a4
    var mode: ScanMode = .document
    var cameraInfo = ""
    var cameraAllowed = true
    var busy = false
    var errorText: String?

    // Overview
    var overviewImage: CGImage?        // flattened page
    var overviewFound = true
    var singleDPI: Double = 0
    /// Live page outline in the camera view, normalized 0...1 (TL, TR, BR, BL).
    var liveQuad: [CGPoint]? = nil
    var liveFrameAspect: CGFloat = 3.0 / 4.0
    // Captured photo + editable corners (photo pixels, top-left origin).
    var photo: CIImage?
    var photoPreview: CGImage?         // downscaled for the corner editor
    var photoSize: CGSize = .zero
    var quad: [CGPoint] = []
    var detectedQuad: [CGPoint]? = nil

    // Sweep
    var live = SweepLive()
    var torchOn = false
    var stitchProgress: Double = 0
    var result: ScanResult?

    let camera = CameraController()
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var engine: SweepEngine?

    var canvasDPI: Double {
        let inch = paper.inches
        let maxPixels = 60_000_000.0
        return min(mode.targetDPI, (maxPixels / Double(inch.width * inch.height)).squareRoot()).rounded()
    }

    var canvasSize: CGSize {
        let inch = paper.inches
        return CGSize(width: (Double(inch.width) * canvasDPI).rounded(), height: (Double(inch.height) * canvasDPI).rounded())
    }

    // MARK: - Flow

    func startOverview() async {
        cameraAllowed = await CameraController.requestAccess()
        guard cameraAllowed else { return }
        step = .overview
        liveQuad = nil
        cameraInfo = await camera.configure(mode: .photo, lens: .wide)
        startLiveDetection()
        camera.start()
    }

    /// Detects the page in the preview frames and publishes a smoothed outline.
    private func startLiveDetection() {
        var n = 0
        camera.onFrame = { [weak self] pb in
            n += 1
            guard n % 3 == 0 else { return }
            let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
            let q = PageDetector.detect(in: pb)?.map { CGPoint(x: $0.x / w, y: $0.y / h) }
            DispatchQueue.main.async {
                guard let self, self.step == .overview else { return }
                self.liveFrameAspect = CGFloat(w / h)
                if let q {
                    if let old = self.liveQuad {
                        self.liveQuad = zip(old, q).map { CGPoint(x: $0.x * 0.5 + $1.x * 0.5, y: $0.y * 0.5 + $1.y * 0.5) }
                    } else {
                        self.liveQuad = q
                    }
                } else {
                    self.liveQuad = nil
                }
            }
        }
    }

    func captureOverview() async {
        busy = true
        defer { busy = false }
        camera.onFrame = nil
        guard let data = await camera.capturePhoto(),
              let raw = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            errorText = "Could not take the photo. Try again."
            startLiveDetection()
            return
        }
        camera.stop()
        let e = raw.extent
        let img = raw.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        photo = img
        photoSize = e.size
        let ps = min(1, 1600 / max(e.width, e.height))
        photoPreview = ci.createCGImage(img.transformed(by: CGAffineTransform(scaleX: ps, y: ps)),
                                        from: CGRect(x: 0, y: 0, width: (e.width * ps).rounded(.down), height: (e.height * ps).rounded(.down)))
        let found = PageDetector.detect(in: img)?.map { CGPoint(x: $0.x, y: $0.y) }
        detectedQuad = found
        overviewFound = found != nil
        quad = found ?? fullQuad
        step = .corners
    }

    var fullQuad: [CGPoint] {
        [CGPoint(x: 0, y: 0), CGPoint(x: photoSize.width, y: 0),
         CGPoint(x: photoSize.width, y: photoSize.height), CGPoint(x: 0, y: photoSize.height)]
    }

    /// Flattens the photo with the (possibly edited) corners.
    func applyCorners() async {
        guard let photo else { return }
        busy = true
        defer { busy = false }
        let q = quad.map { Vec2(Double($0.x), Double($0.y)) }
        let native = PageDetector.nativeSize(of: q)
        let inch = paper.inches
        // Keep the native horizontal resolution; the aspect ratio comes from the paper size.
        let w = native.width.rounded()
        let size = CGSize(width: w, height: (w * inch.height / inch.width).rounded())
        let ci = ci
        let img = await Task.detached(priority: .userInitiated) {
            ci.createCGImage(PageDetector.rectify(photo, quad: q, size: size), from: CGRect(origin: .zero, size: size),
                             format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }.value
        overviewImage = img
        singleDPI = Double(w) / Double(inch.width)
        step = .overviewReview
    }

    func editCorners() {
        step = .corners
    }

    func retakeOverview() {
        overviewImage = nil
        photo = nil
        photoPreview = nil
        Task { await startOverview() }
    }

    func startSweep() async {
        guard let ov = overviewImage else { return }
        step = .sweep
        live = SweepLive()
        cameraInfo = await camera.configure(mode: .video, lens: mode.lens)
        let size = canvasSize
        let ovW = min(2400, ov.width)
        let ovH = Int((Double(ovW) * Double(size.height) / Double(size.width)).rounded())
        let gray = GrayImage.render(CIImage(cgImage: ov), width: ovW, height: ovH, context: ci)
        let eng = SweepEngine(overview: gray, canvasSize: size, canvasDPI: canvasDPI, targetDPI: mode.targetDPI)
        eng.onUpdate = { [weak self] live in self?.live = live }
        eng.onTrackingStarted = { [weak self] in self?.camera.lockExposure(true) }
        engine = eng
        camera.onFrame = { [weak eng] pb in eng?.handle(pb) }
        camera.start()
    }

    func toggleTorch() {
        torchOn.toggle()
        camera.setTorch(torchOn)
    }

    func finishSweep() async {
        guard let eng = engine, let ov = overviewImage else { return }
        camera.onFrame = nil
        camera.setTorch(false)
        torchOn = false
        camera.lockExposure(false)
        camera.stop()
        step = .stitching
        stitchProgress = 0
        let keyframes = await eng.finish()
        let size = canvasSize
        let canvasDPI = canvasDPI
        let singleDPI = singleDPI
        let coverage = live.coverage
        let ci = ci
        let out = await Task.detached(priority: .userInitiated) { () -> ScanResult? in
            let base = CIImage(cgImage: ov).transformed(by: CGAffineTransform(
                scaleX: size.width / CGFloat(ov.width), y: size.height / CGFloat(ov.height)))
            guard let stitched = Stitcher.stitch(base: base, keyframes: keyframes, canvasSize: size, context: ci,
                                                 progress: { p in Task { @MainActor in self.stitchProgress = p } })
            else { return nil }
            let dir = ScanModel.newScanFolder()
            let sURL = dir.appendingPathComponent("sweep.jpg")
            let oURL = dir.appendingPathComponent("single-photo.jpg")
            _ = Stitcher.writeJPEG(stitched, to: sURL, dpi: canvasDPI)
            _ = Stitcher.writeJPEG(ov, to: oURL, dpi: singleDPI)
            let dpis = keyframes.map { $0.dpi }.sorted()
            return ScanResult(single: ov, stitched: stitched, singleDPI: singleDPI, canvasDPI: canvasDPI,
                              sweepDPI: dpis.isEmpty ? 0 : dpis[dpis.count / 2], coverage: coverage,
                              keyframes: keyframes.count, stitchedURL: sURL, singleURL: oURL)
        }.value
        eng.cleanup()
        engine = nil
        if let out {
            result = out
            step = .result
        } else {
            errorText = "Stitching failed (out of memory?). Try a smaller paper size."
            step = .setup
        }
    }

    func cancelSweep() {
        camera.onFrame = nil
        camera.setTorch(false)
        torchOn = false
        camera.lockExposure(false)
        engine?.cleanup()
        engine = nil
        step = .overviewReview
        camera.stop()
    }

    func reset() {
        camera.onFrame = nil
        camera.stop()
        result = nil
        overviewImage = nil
        photo = nil
        photoPreview = nil
        live = SweepLive()
        step = .setup
    }

    nonisolated static func newScanFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = docs.appendingPathComponent("Scan \(f.string(from: Date()))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

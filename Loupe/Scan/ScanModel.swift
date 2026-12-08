import SwiftUI
import CoreImage
import Observation
import simd

struct DetailResult {
    var single: CGImage
    var stitched: CGImage
    var singleDPI: Double
    var canvasDPI: Double
    var shotDPI: Double
    var placed: Int
}

@MainActor
@Observable
final class ScanModel {
    // Navigation: empty path = home. Back pops one step, Cancel returns home.
    var path: [Step] = []
    var current: Step? { path.last }

    // Options
    var kind: ScanKind = .quick
    var paper: PaperSpec = .auto
    var customPapers: [PaperSpec] = ScanModel.loadCustomPapers()
    var shotCols = 2
    var shotRows = 2
    var macro = false
    var autoCapture = true

    var cameraAllowed = true
    var busy = false
    var errorText: String?
    var toast: String?

    // Camera (page / ID capture)
    var liveQuad: [CGPoint]? = nil
    var liveFrameAspect: CGFloat = 3.0 / 4.0
    var captures: [CameraPurpose: Capture] = [:]
    var flat: [CameraPurpose: CGImage] = [:]       // flattened pages
    var pageAspect: Double = 1.414                   // h / w of the flattened page (for Auto paper)

    // Multi-shot
    var shotStatus: [ShotStatus] = []
    var shotThumbs: [Int: CGImage] = [:]
    var shotTarget = 0
    var shotLive = ShotLive()
    var flash = false
    private var keyframes: [Int: Keyframe] = [:]
    private var engine: ShotEngine?
    private var localizer: ShotLocalizer?
    private var shotDir: URL?
    var detail: DetailResult?
    var stitchProgress = 0.0
    private var stitchToken = UUID()

    // Edit
    var editSource: CGImage?
    var filter: ScanFilter = .enhance
    var quarterTurns = 0
    var editPreview: CGImage?
    var filterThumbs: [ScanFilter: CGImage] = [:]
    var title = ""
    var category: ScanCategory = .document

    let camera = CameraController()
    let ci = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Options

    var plan: ShotPlan {
        let s = canvasSize
        return ShotPlan(cols: shotCols, rows: shotRows, canvasWidth: Double(s.width), canvasHeight: Double(s.height))
    }

    var pageInches: CGSize { paper.inches(aspect: pageAspect) }

    var targetDPI: Double { macro ? 1200 : 600 }

    var canvasDPI: Double {
        let inch = pageInches
        return min(targetDPI, (60_000_000.0 / Double(inch.width * inch.height)).squareRoot()).rounded()
    }

    var canvasSize: CGSize {
        let inch = pageInches
        return CGSize(width: (Double(inch.width) * canvasDPI).rounded(), height: (Double(inch.height) * canvasDPI).rounded())
    }

    var allPapers: [PaperSpec] { PaperSpec.presets + customPapers }

    func addCustomPaper(name: String, w: Double, h: Double) {
        let p = PaperSpec(name: name.isEmpty ? "Custom" : name, widthMM: w, heightMM: h)
        customPapers.append(p)
        paper = p
        if let d = try? JSONEncoder().encode(customPapers) { UserDefaults.standard.set(d, forKey: "customPapers") }
    }

    static func loadCustomPapers() -> [PaperSpec] {
        guard let d = UserDefaults.standard.data(forKey: "customPapers") else { return [] }
        return (try? JSONDecoder().decode([PaperSpec].self, from: d)) ?? []
    }

    // MARK: - Navigation

    func start(_ k: ScanKind) async {
        cameraAllowed = await CameraController.requestAccess()
        guard cameraAllowed else { errorText = "Camera access is off. Turn it on in Settings › Loupe."; return }
        kind = k
        captures = [:]
        flat = [:]
        detail = nil
        keyframes = [:]
        if k == .idCard { paper = .idCard; category = .idCard }
        else if paper == .idCard { paper = .auto; category = .document }
        title = defaultTitle()
        push(.camera(k == .idCard ? .idFront : .page))
    }

    func push(_ s: Step) {
        path.append(s)
        enter(s)
    }

    func back() {
        guard !path.isEmpty else { return }
        let leaving = path.removeLast()
        if leaving == .stitching { stitchToken = UUID() }    // cancels the running stitch
        if let s = path.last { enter(s) } else { stopCamera() }
    }

    func cancelAll() {
        stitchToken = UUID()
        stopCamera()
        path = []
        captures = [:]
        flat = [:]
        detail = nil
        keyframes = [:]
        cleanupShots()
    }

    private func enter(_ s: Step) {
        switch s {
        case .camera(let p):
            Task { await openPageCamera(p) }
        case .shots:
            Task { await openShotCamera() }
        default:
            stopCamera()
        }
    }

    private func stopCamera() {
        camera.onFrame = nil
        camera.setTorch(false)
        camera.stop()
    }

    // MARK: - Page camera (live outline)

    private func openPageCamera(_ p: CameraPurpose) async {
        liveQuad = nil
        await camera.configure(mode: .photo, lens: .wide)
        var n = 0
        camera.onFrame = { [weak self] pb in
            n += 1
            guard n % 3 == 0 else { return }
            let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
            let q = PageDetector.detect(in: pb)?.map { CGPoint(x: $0.x / w, y: $0.y / h) }
            DispatchQueue.main.async {
                guard let self, case .camera = self.current else { return }
                self.liveFrameAspect = CGFloat(w / h)
                if let q, let old = self.liveQuad {
                    self.liveQuad = zip(old, q).map { CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2) }
                } else {
                    self.liveQuad = q
                }
            }
        }
        camera.start()
    }

    func capturePage() async {
        guard case .camera(let purpose) = current, !busy else { return }
        busy = true
        defer { busy = false }
        flashNow()
        guard let data = await camera.capturePhoto(),
              let raw = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            errorText = "Could not take the photo. Try again."
            return
        }
        let e = raw.extent
        let img = raw.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        let ps = min(1, 1600 / max(e.width, e.height))
        guard let preview = ci.createCGImage(img.transformed(by: CGAffineTransform(scaleX: ps, y: ps)),
                                             from: CGRect(x: 0, y: 0, width: (e.width * ps).rounded(.down), height: (e.height * ps).rounded(.down)))
        else { return }
        let found = PageDetector.detect(in: img)?.map { CGPoint(x: $0.x, y: $0.y) }
        var cap = Capture(photo: img, preview: preview, size: e.size, quad: [], detected: found)
        cap.quad = found ?? cap.full
        captures[purpose] = cap
        push(.corners(purpose))
    }

    // MARK: - Corners

    func setQuad(_ q: [CGPoint], for p: CameraPurpose) { captures[p]?.quad = q }

    func confirmCorners(_ p: CameraPurpose) async {
        guard let cap = captures[p] else { return }
        busy = true
        defer { busy = false }
        let q = cap.quad.map { Vec2(Double($0.x), Double($0.y)) }
        let native = PageDetector.nativeSize(of: q)
        let aspect = Double(native.height / max(1, native.width))
        let spec = paper
        let size: CGSize
        if spec.isAuto {
            size = CGSize(width: native.width.rounded(), height: native.height.rounded())
        } else {
            let inch = spec.inches(aspect: aspect)
            // Keep the native resolution along the longer side.
            let ppi = max(native.width / inch.width, native.height / inch.height)
            size = CGSize(width: (inch.width * ppi).rounded(), height: (inch.height * ppi).rounded())
        }
        let ci = ci
        let photo = cap.photo
        let img = await Task.detached(priority: .userInitiated) {
            ci.createCGImage(PageDetector.rectify(photo, quad: q, size: size), from: CGRect(origin: .zero, size: size),
                             format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }.value
        guard let img else { errorText = "Could not flatten the page."; return }
        flat[p] = img
        if p == .page { pageAspect = Double(img.height) / Double(img.width) }

        switch (kind, p) {
        case (.idCard, .idFront):
            push(.camera(.idBack))
        case (.idCard, _):
            openEditor(source: composeID())
        case (.detail, _):
            prepareShots()
            push(.shots)
        default:
            openEditor(source: img)
        }
    }

    // MARK: - ID card

    /// Front above back, at real size, on an A4 page (300 dpi).
    private func composeID() -> CGImage? {
        let dpi = 300.0
        let page = CGSize(width: 8.27 * dpi, height: 11.69 * dpi)
        let card = CGSize(width: 85.6 / 25.4 * dpi, height: 53.98 / 25.4 * dpi)
        var out = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: page))
        let slots = [(CameraPurpose.idFront, page.height * 0.70), (CameraPurpose.idBack, page.height * 0.36)]
        for (p, cy) in slots {
            guard let img = flat[p] else { continue }
            let c = CIImage(cgImage: img)
            let sx = card.width / c.extent.width, sy = card.height / c.extent.height
            let placed = c.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: (page.width - card.width) / 2, y: cy - card.height / 2))
            out = placed.composited(over: out)
        }
        return ci.createCGImage(out, from: CGRect(origin: .zero, size: page))
    }

    // MARK: - Multi-shot

    private func prepareShots() {
        guard let ov = flat[.page] else { return }
        let size = canvasSize
        let ovW = min(3000, ov.width)
        let ovH = Int((Double(ovW) * Double(size.height) / Double(size.width)).rounded())
        let gray = GrayImage.render(CIImage(cgImage: ov), width: ovW, height: ovH, context: ci)
        let loc = ShotLocalizer(overview: gray, canvasWidth: Double(size.width), canvasHeight: Double(size.height))
        localizer = loc
        let pl = plan
        shotStatus = Array(repeating: .todo, count: pl.count)
        shotThumbs = [:]
        keyframes = [:]
        shotTarget = 0
        cleanupShots()
        shotDir = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: shotDir!, withIntermediateDirectories: true)
        let eng = ShotEngine(localizer: loc, plan: pl)
        eng.onUpdate = { [weak self] l in self?.shotLive = l }
        eng.onAutoCapture = { [weak self] in Task { await self?.captureShot(auto: true) } }
        engine = eng
    }

    private func openShotCamera() async {
        guard let eng = engine else { return }
        shotLive = ShotLive()
        eng.autoCapture = autoCapture
        eng.setTarget(shotTarget)
        eng.setPaused(false)
        await camera.configure(mode: .photo, lens: macro ? .ultraWide : .wide)
        camera.onFrame = { [weak eng] pb in eng?.handle(pb) }
        camera.start()
    }

    func selectShot(_ i: Int) {
        shotTarget = i
        engine?.setTarget(i)
    }

    func setAuto(_ on: Bool) {
        autoCapture = on
        engine?.autoCapture = on
        engine?.setPaused(false)
    }

    var allShotsDone: Bool { !shotStatus.isEmpty && shotStatus.allSatisfy { $0 == .done } }
    var shotsDone: Int { shotStatus.filter { $0 == .done }.count }

    func captureShot(auto: Bool = false) async {
        guard current == .shots, let loc = localizer, let dir = shotDir, !busy else { engine?.setPaused(false); return }
        let i = shotTarget
        busy = true
        engine?.setPaused(true)
        flashNow()
        let live = engine?.recentFix()
        let data = await camera.capturePhoto()
        busy = false
        guard let data else { engine?.setPaused(false); return }
        shotStatus[i] = .placing
        // Next target right away, so the user can keep going while this one is placed.
        if let next = nextTodo(after: i) { selectShot(next) }
        engine?.setPaused(false)

        let url = dir.appendingPathComponent("shot\(i)-\(UUID().uuidString.prefix(4)).heic")
        let pl = plan
        let ci = ci
        let result = await Task.detached(priority: .userInitiated) { () -> (Keyframe, CGImage)? in
            try? data.write(to: url)
            guard let raw = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
            let e = raw.extent
            let img = raw.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            let lw = 540, lh = Int((540 * e.height / e.width).rounded())
            let low = GrayImage.render(img, width: lw, height: lh, context: ci)
            var guesses = [Mat3]()
            if let lf = live { guesses.append(lf.h * H3.scale(Double(lf.w) / Double(lw))) }
            let s0 = pl.idealScale(frameWidth: lw, frameHeight: lh)
            guesses += ShotLocalizer.guesses(center: pl.center(i), frameWidth: lw, frameHeight: lh,
                                             scales: [0.8, 0.9, 1.0, 1.11, 1.25, 1.5].map { $0 * s0 },
                                             rotations: [0, -0.06, 0.06])
            guard let rough = loc.locate(low, guesses: guesses, searchFraction: 0.45, keep: 3) else { return nil }
            let hw = 1512, hh = Int((1512 * e.height / e.width).rounded())
            let high = GrayImage.render(img, width: hw, height: hh, context: ci)
            let r = Double(hw) / Double(lw)
            let fine = loc.refine(high, guess: rough.h * H3.scale(1 / r))
                ?? ShotLocalizer.Fix(h: rough.h * H3.scale(1 / r), inliers: rough.inliers, gain: rough.gain)
            let toCanvas = fine.h * H3.scale(Double(hw) / Double(e.width))
            let canvasPerPhotoPx = H3.localScale(toCanvas, at: Vec2(Double(e.width) / 2, Double(e.height) / 2))
            let kf = Keyframe(url: url, size: e.size, frameToCanvas: toCanvas, sharpness: Double(fine.inliers),
                              dpi: canvasPerPhotoPx > 0 ? 1 / canvasPerPhotoPx : 0, gain: fine.gain)
            let ts = 160 / e.width
            guard let thumb = ci.createCGImage(img.transformed(by: CGAffineTransform(scaleX: ts, y: ts)),
                                               from: CGRect(x: 0, y: 0, width: 160, height: (e.height * ts).rounded(.down)))
            else { return nil }
            return (kf, thumb)
        }.value

        if let (kf, thumb) = result {
            var k = kf
            k.dpi = k.dpi * canvasDPI          // photo px per canvas px -> photo px per inch
            keyframes[i] = k
            shotThumbs[i] = thumb
            shotStatus[i] = .done
        } else {
            shotStatus[i] = .failed
            selectShot(i)
            toast = "Shot \(i + 1) could not be placed on the page. Please retake it."
        }
    }

    private func nextTodo(after i: Int) -> Int? {
        let n = shotStatus.count
        for d in 1..<max(2, n) {
            let j = (i + d) % n
            if shotStatus[j] == .todo || shotStatus[j] == .failed { return j }
        }
        return nil
    }

    func stitch() async {
        guard let ov = flat[.page], !keyframes.isEmpty else { return }
        push(.stitching)
        let token = UUID()
        stitchToken = token
        stitchProgress = 0
        let size = canvasSize
        let kfs = Array(keyframes.values)
        let ci = ci
        let canvasDPI = canvasDPI
        let stitched = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let base = CIImage(cgImage: ov).transformed(by: CGAffineTransform(
                scaleX: size.width / CGFloat(ov.width), y: size.height / CGFloat(ov.height)))
            return Stitcher.stitch(base: base, keyframes: kfs, canvasSize: size, context: ci,
                                   progress: { p in Task { @MainActor in self.stitchProgress = p } })
        }.value
        guard stitchToken == token, current == .stitching else { return }   // cancelled with Back
        guard let stitched else {
            errorText = "Stitching failed (memory). Try fewer shots or a smaller paper."
            back()
            return
        }
        let dpis = kfs.map { $0.dpi }.sorted()
        detail = DetailResult(single: ov, stitched: stitched, singleDPI: Double(ov.width) / Double(pageInches.width),
                              canvasDPI: canvasDPI, shotDPI: dpis[dpis.count / 2], placed: kfs.count)
        path.removeLast()
        push(.compare)
    }

    private func cleanupShots() {
        engine = nil
        if let d = shotDir { try? FileManager.default.removeItem(at: d) }
        shotDir = nil
    }

    // MARK: - Edit & save

    func openEditor(source: CGImage?) {
        guard let source else { return }
        editSource = source
        quarterTurns = 0
        filterThumbs = [:]
        if kind == .idCard { category = .idCard }
        push(.edit)
        renderPreviews()
    }

    func editDetailResult() {
        openEditor(source: detail?.stitched)
    }

    private func editedCI(_ src: CGImage, filter f: ScanFilter, maxSide: CGFloat? = nil) -> CIImage {
        var img = CIImage(cgImage: src)
        if let m = maxSide {
            let s = min(1, m / max(img.extent.width, img.extent.height))
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        img = f.apply(img)
        if quarterTurns % 4 != 0 {
            img = img.oriented([.up, .left, .down, .right][((quarterTurns % 4) + 4) % 4])
        }
        let e = img.extent
        return img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }

    func renderPreviews() {
        guard let src = editSource else { return }
        let f = filter
        let ci = ci
        Task.detached(priority: .userInitiated) {
            let prev = await self.editedCI(src, filter: f, maxSide: 1600)
            let p = ci.createCGImage(prev, from: prev.extent)
            await MainActor.run { self.editPreview = p }
            if await self.filterThumbs.isEmpty {
                var thumbs: [ScanFilter: CGImage] = [:]
                for x in ScanFilter.allCases {
                    let t = await self.editedCI(src, filter: x, maxSide: 220)
                    thumbs[x] = ci.createCGImage(t, from: t.extent)
                }
                await MainActor.run { self.filterThumbs = thumbs }
            }
        }
    }

    func setFilter(_ f: ScanFilter) { filter = f; renderPreviews() }

    func rotate() {
        quarterTurns += 1
        filterThumbs = [:]
        renderPreviews()
    }

    func save(store: ScanStore) async {
        guard let src = editSource else { return }
        busy = true
        defer { busy = false }
        let img = editedCI(src, filter: filter)
        let ci = ci
        guard let cg = await Task.detached(priority: .userInitiated, operation: {
            ci.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }).value else { errorText = "Could not save."; return }
        var inches: CGSize? = kind == .idCard ? CGSize(width: 8.27, height: 11.69) : (paper.isAuto ? nil : pageInches)
        if quarterTurns % 2 == 1, let i = inches { inches = CGSize(width: i.height, height: i.width) }
        let dpi = inches.map { Int((Double(cg.width) / Double($0.width)).rounded()) }
            ?? Int((Double(cg.width) / 8.27).rounded())
        let meta = SavedScan(id: UUID(), title: title.isEmpty ? defaultTitle() : title, category: category, date: Date(),
                             kind: kind.rawValue, paper: kind == .idCard ? "ID card" : paper.name, dpi: dpi,
                             widthPx: cg.width, heightPx: cg.height)
        do {
            try await Task.detached { try ScanStore.write(image: cg, meta: meta, pageInches: inches) }.value
        } catch {
            errorText = "Could not save: \(error.localizedDescription)"
            return
        }
        store.reload()
        cancelAll()
        toast = "Saved to \(category.rawValue)"
    }

    func defaultTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let base = kind == .idCard ? "ID Card" : (kind == .detail ? "Detail Scan" : "Scan")
        return "\(base) \(f.string(from: Date()))"
    }

    private func flashNow() {
        flash = true
        Task { try? await Task.sleep(for: .milliseconds(140)); flash = false }
    }
}

import SwiftUI
import CoreImage
import PDFKit
import Observation
import simd

@MainActor
@Observable
final class ScanModel {
    // Flow (shown full screen while not empty). Back pops one step; Cancel leaves the flow.
    var path: [FlowStep] = []
    var current: FlowStep? { path.last }
    var isScanning: Bool { !path.isEmpty }

    // Options (remembered)
    var kind: ScanKind = .scan
    var paper: PaperSpec = .auto
    var customPapers: [PaperSpec] = ScanModel.loadCustomPapers()
    var flashMode: FlashMode = FlashMode(rawValue: UserDefaults.standard.string(forKey: "flashMode") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(flashMode.rawValue, forKey: "flashMode"); applyTorch() }
    }
    var edgeMode: EdgeMode = EdgeMode(rawValue: UserDefaults.standard.string(forKey: "edgeMode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(edgeMode.rawValue, forKey: "edgeMode"); if edgeMode == .manual { liveQuad = nil } }
    }

    var busy = false
    /// What the camera is for: plain scan, or straight on to Word, Excel, text…
    var mode: CameraMode = .scan
    /// Something for the main screens to do when the scan flow ends.
    var handoff: Handoff?
    var errorText: String?
    var toast: String?

    // Camera
    var liveQuad: [CGPoint]? = nil
    var liveFrameAspect: CGFloat = 3.0 / 4.0
    var flash = false
    var pending: [CameraPurpose: Capture] = [:]     // photos waiting for their corners
    private var idSides: [CameraPurpose: CGImage] = [:]

    // Document being made
    var pages: [ScanPage] = []
    var selectedPage = 0
    var previews: [UUID: CGImage] = [:]
    var filterThumbs: [ScanFilter: CGImage] = [:]
    var title = ""
    var category: ScanCategory = .document

    let camera = CameraController()
    let ci = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Options

    var allPapers: [PaperSpec] { PaperSpec.presets.filter { $0 != .idCard } + customPapers }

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

    // MARK: - Starting

    func startScan(_ k: ScanKind, mode m: CameraMode? = nil) async {
        guard await CameraController.requestAccess() else {
            errorText = "Camera access is off. Turn it on in Settings › Loupe."
            return
        }
        resetDocument()
        kind = k
        mode = m ?? (k == .idCard ? .idCard : .scan)
        category = k == .idCard ? .idCard : .document
        title = defaultTitle()
        push(.camera(k == .idCard ? .idFront : .page))
    }

    /// The tool strip under the shutter: what the next photos are for.
    func switchMode(_ m: CameraMode) {
        guard m != mode, pages.isEmpty, pending.isEmpty else { return }
        switch m {
        case .idPhoto:
            handoff = .idPhoto
            cancelFlow()
            return
        case .idCard:
            kind = .idCard; category = .idCard
            idSides = [:]
            path = [.camera(.idFront)]
        default:
            if kind == .idCard {
                kind = .scan; category = .document
                path = [.camera(.page)]
            }
        }
        mode = m
        title = defaultTitle()
    }

    /// Adds imported images as pages (edges found automatically in Auto mode) and opens the review.
    func importImages(_ datas: [Data]) async {
        if !isScanning { resetDocument(); kind = .scan; category = .document; title = defaultTitle() }
        busy = true
        defer { busy = false }
        var added = 0
        for d in datas {
            guard let raw = CIImage(data: d, options: [.applyOrientationProperty: true]),
                  let cap = makeCapture(raw, detect: edgeMode == .auto) else { continue }
            if await addPage(from: cap, autoCropOnly: true) { added += 1 }
        }
        if added == 0 { errorText = "Could not read the selected images."; if pages.isEmpty { path = [] }; return }
        showReview()
    }

    /// Imports PDF pages (rendered at 200 dpi) and images from Files.
    func importFiles(_ urls: [URL]) async {
        var images = [Data]()
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) {
                for i in 0..<doc.pageCount {
                    guard let p = doc.page(at: i) else { continue }
                    let b = p.bounds(for: .mediaBox)
                    let scale = 200.0 / 72.0
                    let img = p.thumbnail(of: CGSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
                    if let d = img.jpegData(compressionQuality: 0.92) { images.append(d) }
                }
            } else if let d = try? Data(contentsOf: url) {
                images.append(d)
            }
        }
        // PDF pages are already flat: keep them whole.
        let mode = edgeMode
        let onlyPDF = urls.allSatisfy { $0.pathExtension.lowercased() == "pdf" }
        if onlyPDF { edgeMode = .manual }
        await importImages(images)
        if onlyPDF { edgeMode = mode }
    }

    private func resetDocument() {
        pages = []
        previews = [:]
        pending = [:]
        idSides = [:]
        selectedPage = 0
        filterThumbs = [:]
    }

    // MARK: - Navigation

    func push(_ s: FlowStep) {
        path.append(s)
        enter(s)
    }

    func back() {
        guard !path.isEmpty else { return }
        path.removeLast()
        if let s = path.last { enter(s) } else { stopCamera() }
    }

    /// Leaves the scan. Pages not saved are dropped.
    func cancelFlow() {
        stopCamera()
        path = []
        resetDocument()
    }

    var hasUnsavedPages: Bool { !pages.isEmpty || !pending.isEmpty }

    /// From the camera (while adding a page) back to the pages.
    func returnToReview() {
        if path.contains(.review) { path = [.review]; stopCamera(); renderPreviews() }
    }

    private func showReview() {
        path = [.review]
        stopCamera()
        selectedPage = max(0, pages.count - 1)
        renderPreviews()
    }

    func addAnotherPage() {
        push(.camera(.page))
    }

    private func enter(_ s: FlowStep) {
        switch s {
        case .camera: Task { await openCamera() }
        default: stopCamera()
        }
    }

    private func stopCamera() {
        camera.onFrame = nil
        camera.setTorch(false)
        camera.stop()
    }

    private func applyTorch() {
        if case .camera = current { camera.setTorch(flashMode == .on) }
    }

    // MARK: - Camera

    private func openCamera() async {
        liveQuad = nil
        await camera.configure(mode: .photo, lens: .wide)
        var n = 0
        camera.onFrame = { [weak self] pb in
            n += 1
            guard n % 3 == 0 else { return }
            let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))
            let q = PageDetector.detect(in: pb)?.map { CGPoint(x: $0.x / w, y: $0.y / h) }
            DispatchQueue.main.async {
                guard let self, case .camera = self.current, self.edgeMode == .auto else { return }
                self.liveFrameAspect = CGFloat(w / h)
                if let q, let old = self.liveQuad {
                    self.liveQuad = zip(old, q).map { CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2) }
                } else {
                    self.liveQuad = q
                }
            }
        }
        camera.start()
        camera.setTorch(flashMode == .on)
    }

    func capture() async {
        guard case .camera(let purpose) = current, !busy else { return }
        busy = true
        defer { busy = false }
        flash = true
        Task { try? await Task.sleep(for: .milliseconds(140)); flash = false }
        guard let data = await camera.capturePhoto(flash: flashMode == .flash),
              let raw = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let cap = makeCapture(raw, detect: edgeMode == .auto) else {
            errorText = "Could not take the photo. Try again."
            return
        }
        pending[purpose] = cap
        push(.corners(.new(purpose)))
    }

    private func makeCapture(_ raw: CIImage, detect: Bool) -> Capture? {
        let e = raw.extent
        let img = raw.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        let ps = min(1, 1600 / max(e.width, e.height))
        guard let preview = ci.createCGImage(img.transformed(by: CGAffineTransform(scaleX: ps, y: ps)),
                                             from: CGRect(x: 0, y: 0, width: (e.width * ps).rounded(.down),
                                                          height: (e.height * ps).rounded(.down)))
        else { return nil }
        let found = detect ? PageDetector.detect(in: img)?.map { CGPoint(x: $0.x, y: $0.y) } : nil
        var cap = Capture(photo: img, preview: preview, size: e.size, quad: [], detected: found)
        cap.quad = found ?? (detect ? cap.full : cap.inset)
        return cap
    }

    // MARK: - Corners

    func capture(for t: CornerTarget) -> Capture? {
        switch t {
        case .new(let p): return pending[p]
        case .page(let id): return pages.first { $0.id == id }?.capture
        }
    }

    func setQuad(_ q: [CGPoint], for t: CornerTarget) {
        switch t {
        case .new(let p): pending[p]?.quad = q
        case .page(let id): if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].capture?.quad = q }
        }
    }

    func cropPage(_ id: UUID) {
        guard pages.first(where: { $0.id == id })?.capture != nil else { return }
        push(.corners(.page(id)))
    }

    func confirmCorners(_ t: CornerTarget, quad: [CGPoint]) async {
        setQuad(quad, for: t)
        guard let cap = capture(for: t) else { return }
        busy = true
        defer { busy = false }
        guard let flat = await flatten(cap, paper: kind == .idCard ? .idCard : paper) else {
            errorText = "Could not flatten the page."
            return
        }
        switch t {
        case .page(let id):
            if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].flat = flat }
            previews[id] = nil
            back()
            renderPreviews()
        case .new(.idFront):
            idSides[.idFront] = flat       // the photo stays in `pending`, so Back can return to its corners
            push(.camera(.idBack))
        case .new(.idBack):
            idSides[.idBack] = flat
            pending[.idBack] = nil
            if let sheet = composeID() { pages.append(ScanPage(capture: nil, flat: sheet, filter: .enhance)) }
            showReview()
        case .new(.page):
            pages.append(ScanPage(capture: cap, flat: flat))
            pending[.page] = nil
            showReview()
        }
    }

    @discardableResult
    private func addPage(from cap: Capture, autoCropOnly: Bool) async -> Bool {
        guard let flat = await flatten(cap, paper: paper) else { return false }
        pages.append(ScanPage(capture: cap, flat: flat))
        return true
    }

    private func flatten(_ cap: Capture, paper spec: PaperSpec) async -> CGImage? {
        let q = cap.quad.map { Vec2(Double($0.x), Double($0.y)) }
        let native = PageDetector.nativeSize(of: q)
        let size: CGSize
        if spec.isAuto {
            size = CGSize(width: max(1, native.width.rounded()), height: max(1, native.height.rounded()))
        } else {
            let inch = spec.inches(aspect: 1)
            // Portrait/landscape follows the outline; keep the native resolution along the longer side.
            let landscape = native.width > native.height
            let iw = landscape ? max(inch.width, inch.height) : min(inch.width, inch.height)
            let ih = landscape ? min(inch.width, inch.height) : max(inch.width, inch.height)
            let ppi = max(native.width / iw, native.height / ih)
            size = CGSize(width: (iw * ppi).rounded(), height: (ih * ppi).rounded())
        }
        let ci = ci
        let photo = cap.photo
        return await Task.detached(priority: .userInitiated) {
            ci.createCGImage(PageDetector.rectify(photo, quad: q, size: size), from: CGRect(origin: .zero, size: size),
                             format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }.value
    }

    /// Front above back, at real size, on an A4 sheet (300 dpi).
    private func composeID() -> CGImage? {
        let dpi = 300.0
        let page = CGSize(width: 8.27 * dpi, height: 11.69 * dpi)
        let card = CGSize(width: 85.6 / 25.4 * dpi, height: 53.98 / 25.4 * dpi)
        var out = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: page))
        for (p, cy) in [(CameraPurpose.idFront, page.height * 0.70), (CameraPurpose.idBack, page.height * 0.36)] {
            guard let img = idSides[p] else { continue }
            let c = CIImage(cgImage: img)
            let placed = c.transformed(by: CGAffineTransform(scaleX: card.width / c.extent.width, y: card.height / c.extent.height))
                .transformed(by: CGAffineTransform(translationX: (page.width - card.width) / 2, y: cy - card.height / 2))
            out = placed.composited(over: out)
        }
        return ci.createCGImage(out, from: CGRect(origin: .zero, size: page))
    }

    /// Changes the paper size and re-flattens every page that still has its photo.
    func setPaper(_ p: PaperSpec) async {
        paper = p
        guard kind == .scan else { return }
        busy = true
        defer { busy = false }
        for i in pages.indices {
            guard let cap = pages[i].capture, let flat = await flatten(cap, paper: p) else { continue }
            pages[i].flat = flat
            previews[pages[i].id] = nil
        }
        renderPreviews()
    }

    // MARK: - Review

    func edited(_ p: ScanPage, maxSide: CGFloat? = nil, filter: ScanFilter? = nil) -> CIImage {
        var img = CIImage(cgImage: p.flat)
        if let m = maxSide {
            let s = min(1, m / max(img.extent.width, img.extent.height))
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        img = (filter ?? p.filter).apply(img)
        let t = ((p.turns % 4) + 4) % 4
        if t != 0 { img = img.oriented([.up, .left, .down, .right][t]) }
        let e = img.extent
        return img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }

    func renderPreviews() {
        let ci = ci
        for p in pages where previews[p.id] == nil {
            let img = edited(p, maxSide: 1400)
            Task.detached(priority: .userInitiated) {
                let cg = ci.createCGImage(img, from: img.extent)
                await MainActor.run { self.previews[p.id] = cg }
            }
        }
        renderFilterThumbs()
    }

    private func renderFilterThumbs() {
        guard pages.indices.contains(selectedPage) else { filterThumbs = [:]; return }
        let p = pages[selectedPage]
        let ci = ci
        let inputs = ScanFilter.allCases.map { ($0, edited(p, maxSide: 200, filter: $0)) }
        Task.detached(priority: .utility) {
            var out: [ScanFilter: CGImage] = [:]
            for (f, img) in inputs { out[f] = ci.createCGImage(img, from: img.extent) }
            let result = out
            await MainActor.run { self.filterThumbs = result }
        }
    }

    func selectPage(_ i: Int) {
        guard i != selectedPage, pages.indices.contains(i) else { return }
        selectedPage = i
        renderFilterThumbs()
    }

    func setFilter(_ f: ScanFilter, allPages: Bool = false) {
        for i in pages.indices where allPages || i == selectedPage {
            pages[i].filter = f
            previews[pages[i].id] = nil
        }
        renderPreviews()
    }

    func rotateSelected() {
        guard pages.indices.contains(selectedPage) else { return }
        pages[selectedPage].turns += 1
        previews[pages[selectedPage].id] = nil
        renderPreviews()
    }

    func deleteSelected() {
        guard pages.indices.contains(selectedPage) else { return }
        pages.remove(at: selectedPage)
        selectedPage = min(selectedPage, max(0, pages.count - 1))
        if pages.isEmpty { cancelFlow() } else { renderFilterThumbs() }
    }

    func movePage(from: Int, to: Int) {
        guard pages.indices.contains(from), pages.indices.contains(to) else { return }
        let p = pages.remove(at: from)
        pages.insert(p, at: to)
        selectedPage = to
    }

    func save(store: ScanStore) async {
        guard !pages.isEmpty else { return }
        busy = true
        defer { busy = false }
        let inputs = pages.map { edited($0) }
        let ci = ci
        let rendered: [CGImage] = await Task.detached(priority: .userInitiated) {
            inputs.compactMap { ci.createCGImage($0, from: $0.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) }
        }.value
        guard rendered.count == pages.count, let first = rendered.first else { errorText = "Could not save."; return }
        // Paper size per page (for the PDF); rotated pages swap it.
        let inches: [CGSize?] = zip(pages, rendered).map { p, img in
            if kind == .idCard { return CGSize(width: 8.27, height: 11.69) }
            if paper.isAuto { return nil }
            let inch = paper.inches(aspect: 1)
            let landscape = img.width > img.height
            return landscape ? CGSize(width: max(inch.width, inch.height), height: min(inch.width, inch.height))
                             : CGSize(width: min(inch.width, inch.height), height: max(inch.width, inch.height))
        }
        let dpi = inches.first.flatMap { $0 }.map { Int((Double(first.width) / Double($0.width)).rounded()) }
            ?? Int((Double(first.width) / 8.27).rounded())
        let meta = SavedScan(id: UUID(), title: title.isEmpty ? defaultTitle() : title, category: category, date: Date(),
                             kind: kind.rawValue, paper: kind == .idCard ? "ID card" : paper.name, dpi: dpi,
                             widthPx: first.width, heightPx: first.height, pageCount: rendered.count)
        do {
            try await Task.detached { try ScanStore.write(pages: rendered, meta: meta, pageInches: inches) }.value
        } catch {
            errorText = "Could not save: \(error.localizedDescription)"
            return
        }
        store.reload()
        if let saved = store.scans.first(where: { $0.id == meta.id }) {
            Task { _ = await store.recognizeText(saved) }   // for search; runs in the background
        }
        let n = rendered.count
        let next = mode.tool
        cancelFlow()
        toast = "Saved · \(n) page\(n == 1 ? "" : "s")"
        if let next { handoff = .open(next, meta.id) }
    }

    #if DEBUG
    /// UI tests cannot drive the system photo picker: with `-testImport` the import buttons use sample pages.
    static var testImport: Bool { ProcessInfo.processInfo.arguments.contains("-testImport") }

    static func samplePhotos(_ n: Int) -> [Data] {
        (0..<n).compactMap { _ in SimulatorCamera.photo() }
    }

    static func samplePDF(pages n: Int) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sample.pdf")
        let r = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        let docs = ProcessInfo.processInfo.arguments.contains("-sampleDocs")
        try? r.pdfData { ctx in
            for i in 1...(docs ? 2 : n) {
                ctx.beginPage()
                (docs ? SampleDocs.page(i) : SimulatorCamera.samplePage(number: i, size: CGSize(width: 595, height: 842)))
                    .draw(in: CGRect(x: 0, y: 0, width: 595, height: 842))
            }
        }.write(to: url)
        return url
    }
    #endif

    func defaultTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return "\(kind == .idCard ? "ID Card" : "Scan") \(f.string(from: Date()))"
    }
}

import SwiftUI
import PencilKit

/// Saved signatures (PNG with transparency), kept privately in Application Support.
enum SignatureStore {
    static var dir: URL {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") { base = FileManager.default.temporaryDirectory }
        #endif
        let d = base.appendingPathComponent("Signatures")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func all() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func save(_ img: UIImage) -> URL? {
        let u = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).png")
        guard let d = img.pngData(), (try? d.write(to: u)) != nil else { return nil }
        return u
    }
}

/// Sign a page: pick or draw a signature, move and resize it on the page, then apply.
struct SignView: View {
    let scan: SavedScan
    let store: ScanStore
    @Bindable var model: ScanModel
    @Environment(Nav.self) private var nav
    @State private var page = 0
    @State private var signatures: [URL] = SignatureStore.all()
    @State private var signature: UIImage?
    @State private var drawing = false
    @State private var center = CGPoint(x: 0.7, y: 0.85)   // on the page, 0…1
    @State private var width: CGFloat = 0.32                // part of the page width
    @State private var baseWidth: CGFloat = 0.32
    @State private var dragStart: CGPoint?
    @State private var tint: Color = .black
    @State private var working = false
    @State private var pageImage: UIImage?
    /// Writing straight on the page with a finger or Pencil.
    @State private var penMode = false
    @State private var pageCanvas = PKCanvasView()
    @State private var penInk = false
    @State private var canvasSize: CGSize = .zero

    var urls: [URL] { store.pageURLs(scan) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                if let pageImage {
                    let r = fitRect(aspect: pageImage.size.width / pageImage.size.height, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: pageImage).resizable()
                            .frame(width: r.width, height: r.height)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                            .position(x: r.midX, y: r.midY)
                        if !penMode {
                            // Tap the paper to write on it.
                            Color.clear.contentShape(Rectangle())
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                                .onTapGesture { startPen() }
                                .accessibilityIdentifier("signPageArea")
                        }
                        if let signature {
                            let w = width * r.width
                            let h = w * signature.size.height / max(1, signature.size.width)
                            Image(uiImage: signature).renderingMode(.template).resizable()
                                .foregroundStyle(tint)
                                .frame(width: w, height: h)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                                .position(x: r.minX + center.x * r.width, y: r.minY + center.y * r.height)
                                .gesture(DragGesture()
                                    .onChanged { v in
                                        if dragStart == nil { dragStart = center }
                                        let s = dragStart!
                                        center = CGPoint(x: min(max(s.x + v.translation.width / r.width, 0), 1),
                                                         y: min(max(s.y + v.translation.height / r.height, 0), 1))
                                    }
                                    .onEnded { _ in dragStart = nil })
                                .simultaneousGesture(MagnifyGesture()
                                    .onChanged { width = min(max(baseWidth * $0.magnification, 0.08), 0.9) }
                                    .onEnded { _ in baseWidth = width })
                                .accessibilityIdentifier("placedSignature")
                                .allowsHitTesting(!penMode)
                        }
                        CanvasRepresentable(canvas: pageCanvas, tool: PKInkingTool(.pen, color: UIColor(tint), width: 3)) {
                            penInk = !pageCanvas.drawing.bounds.isEmpty
                        }
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .allowsHitTesting(penMode)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: penMode ? 2 : 0)
                            .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY).allowsHitTesting(false))
                        .accessibilityIdentifier("pageCanvas")
                        .onAppear { canvasSize = r.size }
                        .onChange(of: r.size) { _, n in canvasSize = n }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(20)

            VStack(spacing: 12) {
                if urls.count > 1 {
                    Stepper("Page \(page + 1) of \(urls.count)", value: $page, in: 0...(urls.count - 1))
                        .accessibilityIdentifier("signPage")
                }
                if penMode {
                    HStack(spacing: 12) {
                        Text("Write on the page with your finger").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear") { pageCanvas.drawing = PKDrawing(); penInk = false }.disabled(!penInk)
                        Button("Done") { penMode = false }.fontWeight(.semibold)
                            .accessibilityIdentifier("penDone")
                    }
                    .frame(minHeight: 44)
                } else if signature == nil {
                    Text("Tap the page to write on it, or add a signature below.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if signature != nil && !penMode {
                    HStack {
                        Text("Size").font(.subheadline).foregroundStyle(.secondary)
                        Slider(value: Binding(get: { width }, set: { width = $0; baseWidth = $0 }), in: 0.08...0.9)
                            .accessibilityIdentifier("signSize")
                        ForEach([Color.black, Color(red: 0.1, green: 0.2, blue: 0.6)], id: \.self) { c in
                            Button { tint = c } label: {
                                Circle().fill(c).frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(Color.accentColor, lineWidth: tint == c ? 2.5 : 0).padding(-4))
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button { drawing = true } label: {
                            Label("Draw", systemImage: "signature")
                                .frame(width: 96, height: 52)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("newSignature")
                        ImportPhotosButton(onPick: { d in
                            #if DEBUG
                            if ScanModel.testImport { importSignature(SampleDocs.signaturePhoto()); return }
                            #endif
                            importSignature(d.first)
                        }) {
                            Label("Photo", systemImage: "photo")
                                .frame(width: 96, height: 52)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("Import a signature from a photo")
                        .accessibilityIdentifier("importSignature")
                        Button { startPen() } label: {
                            Label("Write", systemImage: "pencil.tip")
                                .frame(width: 96, height: 52)
                                .background(penMode ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Write on the page")
                        .accessibilityIdentifier("writeOnPage")
                        ForEach(signatures, id: \.self) { u in
                            if let img = UIImage(contentsOfFile: u.path) {
                                Button { signature = img } label: {
                                    Image(uiImage: img).resizable().scaledToFit().padding(6)
                                        .frame(width: 96, height: 52)
                                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(signature == img ? Color.accentColor : .clear, lineWidth: 2))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        try? FileManager.default.removeItem(at: u)
                                        signatures = SignatureStore.all()
                                    } label: { Label("Delete", systemImage: "trash") }
                                }
                                .accessibilityIdentifier("savedSignature")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Sign")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { Task { await apply() } }
                    .disabled((signature == nil && !penInk) || working)
                    .accessibilityIdentifier("applySignature")
            }
        }
        .overlay { if working { ProgressView().controlSize(.large) } }
        .sheet(isPresented: $drawing) {
            SignaturePad { img in
                if let u = SignatureStore.save(img) { signatures = SignatureStore.all(); signature = UIImage(contentsOfFile: u.path) }
            }
        }
        .task(id: page) {
            let u = urls[min(page, urls.count - 1)]
            pageImage = await Task.detached { UIImage(contentsOfFile: u.path)?.preparingForDisplay() }.value
        }
        .onAppear {
            if signature == nil, let u = signatures.first { signature = UIImage(contentsOfFile: u.path) }
        }
    }

    private func apply() async {
        guard let pageImage, signature != nil || penInk else { return }
        working = true
        defer { working = false }
        let size = pageImage.size
        let ink = UIColor(tint)
        // Handwriting on the page, at the page's resolution.
        let written: UIImage? = penInk && canvasSize.width > 0
            ? pageCanvas.drawing.image(from: CGRect(origin: .zero, size: canvasSize), scale: size.width / canvasSize.width)
            : nil
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let out = UIGraphicsImageRenderer(size: size, format: f).image { _ in
            pageImage.draw(at: .zero)
            if let signature {
                let w = width * size.width, h = w * signature.size.height / max(1, signature.size.width)
                let rect = CGRect(x: center.x * size.width - w / 2, y: center.y * size.height - h / 2, width: w, height: h)
                signature.withTintColor(ink, renderingMode: .alwaysTemplate).draw(in: rect)
            }
            written?.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = out.cgImage else { return }
        do {
            try await store.replacePage(scan, index: page, with: cg)
            model.toast = "Signed page \(page + 1)"
            nav.path.removeLast()
        } catch {
            model.errorText = error.localizedDescription
        }
    }
}

extension SignView {
    private func startPen() {
        penMode = true
    }

    /// A photo of a signature on paper: the paper becomes transparent, the ink is kept and trimmed.
    private func importSignature(_ data: Data?) {
        guard let data, let img = UIImage(data: data), let cut = Self.cutOut(img) else {
            model.errorText = "No signature found in that photo. Try a photo of dark ink on white paper."
            return
        }
        if let u = SignatureStore.save(cut) { signatures = SignatureStore.all(); signature = UIImage(contentsOfFile: u.path) }
    }

    static func cutOut(_ img: UIImage) -> UIImage? {
        let maxSide: CGFloat = 1200
        let k = min(1, maxSide / max(img.size.width, img.size.height))
        let w = Int(img.size.width * k), h = Int(img.size.height * k)
        guard w > 10, h > 10 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        UIGraphicsPushContext(ctx)
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        UIGraphicsPopContext()
        // Paper brightness: a high percentile; ink: clearly darker than it.
        var lum = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(px[i * 4]) * 30
            let g = Int(px[i * 4 + 1]) * 59
            let b = Int(px[i * 4 + 2]) * 11
            lum[i] = UInt8((r + g + b) / 100)
        }
        let paper = Double(lum.sorted()[Int(Double(lum.count) * 0.8)])
        let lo = paper * 0.55, hi = paper * 0.8
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let l = Double(lum[i])
                let a = l <= lo ? 1.0 : l >= hi ? 0.0 : (hi - l) / (hi - lo)
                let o = i * 4
                px[o] = 0; px[o + 1] = 0; px[o + 2] = 0; px[o + 3] = UInt8(a * 255)
                if a > 0.5 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        // Mostly dark: not ink on paper (a dark desk, a photo of something else).
        let inkShare = Double(lum.filter { Double($0) <= lo }.count) / Double(lum.count)
        guard inkShare < 0.3, maxX > minX + 4, maxY > minY + 4, let full = ctx.makeImage() else { return nil }
        let pad = 8
        let crop = CGRect(x: max(0, minX - pad), y: max(0, minY - pad),
                          width: min(w, maxX + pad) - max(0, minX - pad), height: min(h, maxY + pad) - max(0, minY - pad))
        guard let c = full.cropping(to: crop) else { return nil }
        return UIImage(cgImage: c)
    }
}

/// Draw a signature with a finger or Apple Pencil.
struct SignaturePad: View {
    let onSave: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var canvas = PKCanvasView()
    @State private var empty = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ZStack(alignment: .bottom) {
                    CanvasRepresentable(canvas: canvas) { empty = canvas.drawing.bounds.isEmpty }
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator), lineWidth: 0.5))
                        .accessibilityIdentifier("signaturePad")
                    Rectangle().fill(Color(.separator)).frame(height: 1).padding(.horizontal, 30).padding(.bottom, 50)
                        .allowsHitTesting(false)
                }
                .frame(height: 240)
                Text("Sign above the line").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(20)
            .navigationTitle("New Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    Button("Clear") { canvas.drawing = PKDrawing(); empty = true }.disabled(empty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let b = canvas.drawing.bounds.insetBy(dx: -8, dy: -8)
                        let img = canvas.drawing.image(from: b, scale: 3)
                        onSave(img)
                        dismiss()
                    }
                    .disabled(empty)
                    .accessibilityIdentifier("saveSignature")
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct CanvasRepresentable: UIViewRepresentable {
    let canvas: PKCanvasView
    var tool: PKInkingTool = PKInkingTool(.pen, color: .black, width: 4)
    let onChange: () -> Void

    init(canvas: PKCanvasView, tool: PKInkingTool = PKInkingTool(.pen, color: .black, width: 4), onChange: @escaping () -> Void) {
        self.canvas = canvas; self.tool = tool; self.onChange = onChange
    }

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.tool = tool
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        if (uiView.tool as? PKInkingTool)?.color != tool.color { uiView.tool = tool }
    }
    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let onChange: () -> Void
        init(onChange: @escaping () -> Void) { self.onChange = onChange }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { onChange() }
    }
}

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
                        }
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
                if signature != nil {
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
                            Label("New", systemImage: "plus")
                                .frame(width: 96, height: 52)
                                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("newSignature")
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
                    .disabled(signature == nil || working)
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
            if signatures.isEmpty { drawing = true }
        }
    }

    private func apply() async {
        guard let pageImage, let signature else { return }
        working = true
        defer { working = false }
        let size = pageImage.size
        let w = width * size.width, h = w * signature.size.height / max(1, signature.size.width)
        let rect = CGRect(x: center.x * size.width - w / 2, y: center.y * size.height - h / 2, width: w, height: h)
        let ink = UIColor(tint)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let out = UIGraphicsImageRenderer(size: size, format: f).image { _ in
            pageImage.draw(at: .zero)
            signature.withTintColor(ink, renderingMode: .alwaysTemplate).draw(in: rect)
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
    let onChange: () -> Void

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let onChange: () -> Void
        init(onChange: @escaping () -> Void) { self.onChange = onChange }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { onChange() }
    }
}

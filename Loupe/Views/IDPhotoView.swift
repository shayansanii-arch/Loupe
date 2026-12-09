import SwiftUI
import UIKit

/// Passport / visa photo: the person is cut out onto a plain background, sized to the official
/// head height, and laid out on a 10×15 cm print sheet.
struct IDPhotoView: View {
    let store: ScanStore
    @Bindable var model: ScanModel
    @Environment(Nav.self) private var nav
    @State private var portrait: IDPortrait?
    @State private var preparing = false
    @State private var spec = IDPhotoSpec.all[0]
    @State private var background: IDBackground = .white
    @State private var zoom: CGFloat = 1
    @State private var shift: CGSize = .zero
    @State private var dragStart: CGSize?
    @State private var preview: CGImage?
    @State private var showCamera = false
    @State private var saving = false
    private let ci = CIContext(options: [.cacheIntermediates: true])

    var body: some View {
        Group {
            if let portrait { editor(portrait) } else { start }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("ID Photo")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in Task { await load(img) } }.ignoresSafeArea()
        }
        .overlay { if preparing || saving { ProgressView().controlSize(.large) } }
    }

    // MARK: Start

    private var start: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "person.crop.square").font(.system(size: 64, weight: .thin)).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Passport and visa photos").font(.title3.weight(.semibold))
                Text("Stand in front of a plain wall, face the camera, good light on your face. Loupe replaces the background and sizes your head to the official rules.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            VStack(spacing: 12) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showCamera = true } label: {
                        Label("Take Photo", systemImage: "camera").font(.headline)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .foregroundStyle(Color(.systemBackground))
                            .background(Color.primary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("idTakePhoto")
                }
                ImportPhotosButton(onPick: { d in
                    if let first = d.first, let img = UIImage(data: first) { Task { await load(img) } }
                }) {
                    Label("Choose Photo", systemImage: "photo").font(.headline)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityIdentifier("idChoosePhoto")
            }
            .padding(.horizontal, 32)
            Spacer()
        }
    }

    private func load(_ img: UIImage) async {
        preparing = true
        let p = await Task.detached(priority: .userInitiated) { IDPortrait.prepare(img) }.value
        preparing = false
        guard let p else { model.errorText = "Could not read the photo."; return }
        zoom = 1; shift = .zero
        portrait = p
        renderPreview()
    }

    // MARK: Editor

    private func editor(_ p: IDPortrait) -> some View {
        VStack(spacing: 14) {
            if !p.faceFound {
                Label("No face found. Move and zoom the photo by hand.", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("noFace")
            }
            GeometryReader { geo in
                let r = fitRect(aspect: spec.widthMM / spec.heightMM, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Group {
                        if let preview { Image(decorative: preview, scale: 1).resizable() } else { Color(.tertiarySystemFill) }
                    }
                    .frame(width: r.width, height: r.height)
                    .overlay(guides(width: r.width, height: r.height))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .position(x: r.midX, y: r.midY)
                    .gesture(DragGesture()
                        .onChanged { v in
                            if dragStart == nil { dragStart = shift }
                            let mmPerPt = spec.widthMM / r.width
                            shift = CGSize(width: dragStart!.width + v.translation.width * mmPerPt,
                                           height: dragStart!.height + v.translation.height * mmPerPt)
                            renderPreview()
                        }
                        .onEnded { _ in dragStart = nil })
                    .accessibilityIdentifier("idPreview")
                }
            }
            .padding(.horizontal, 40)

            VStack(spacing: 12) {
                HStack {
                    Text("Size").foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Picker("Size", selection: $spec) {
                            ForEach(IDPhotoSpec.all) { s in Text(s.name).tag(s) }
                        }
                    } label: {
                        Text(spec.short).lineLimit(1)
                    }
                    .accessibilityIdentifier("idSpec")
                }
                HStack(spacing: 10) {
                    Text("Background").foregroundStyle(.secondary)
                    Spacer()
                    ForEach(IDBackground.allCases) { b in
                        Button { background = b; renderPreview() } label: {
                            Group {
                                if let c = b.color { Circle().fill(Color(c)) } else {
                                    Image(systemName: "photo").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color(.separator), lineWidth: 0.5))
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: background == b ? 2.5 : 0).padding(-4))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(b.rawValue)
                        .accessibilityIdentifier("bg.\(b.rawValue)")
                    }
                }
                HStack {
                    Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { zoom }, set: { zoom = $0; renderPreview() }), in: 0.8...1.25)
                        .accessibilityIdentifier("idZoom")
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .onChange(of: spec) { renderPreview() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("New Photo") { portrait = nil; preview = nil }.accessibilityIdentifier("idNewPhoto")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save(p) } }.disabled(saving).accessibilityIdentifier("idSave")
            }
        }
    }

    /// Where the head should be: from the top line down to the chin line, inside the oval.
    private func guides(width w: CGFloat, height h: CGFloat) -> some View {
        let k = h / spec.heightMM
        let top = spec.topMM * k, head = spec.headMM * k
        return ZStack(alignment: .topLeading) {
            Ellipse()
                .stroke(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .frame(width: head * 0.72, height: head)
                .position(x: w / 2, y: top + head / 2)
            Path { p in
                for y in [top, top + head] { p.move(to: CGPoint(x: w * 0.2, y: y)); p.addLine(to: CGPoint(x: w * 0.8, y: y)) }
            }
            .stroke(Color.accentColor.opacity(0.5), lineWidth: 0.5)
        }
        .frame(width: w, height: h)
        .allowsHitTesting(false)
    }

    private func renderPreview() {
        guard let p = portrait else { return }
        preview = p.render(spec, background: background, zoom: zoom, shift: shift, dpi: 150, ci: ci)
    }

    private func save(_ p: IDPortrait) async {
        saving = true
        defer { saving = false }
        let spec = spec, bg = background, zoom = zoom, shift = shift, ci = ci
        let result: (CGImage, CGImage, Int)? = await Task.detached(priority: .userInitiated) {
            guard let photo = p.render(spec, background: bg, zoom: zoom, shift: shift, dpi: 600, ci: ci),
                  let photo300 = p.render(spec, background: bg, zoom: zoom, shift: shift, dpi: 300, ci: ci),
                  let (sheet, n) = IDPrintSheet.make(photo300, spec: spec) else { return nil }
            return (sheet, photo, n)
        }.value
        guard let (sheet, photo, copies) = result else { model.errorText = "Could not make the photo."; return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
        let meta = SavedScan(id: UUID(), title: "ID Photo \(spec.short) \(f.string(from: Date()))", category: .photo,
                             date: Date(), kind: "idPhoto", paper: spec.short, dpi: 300,
                             widthPx: sheet.width, heightPx: sheet.height, pageCount: 2)
        let inches: [CGSize?] = [CGSize(width: 4, height: 6), CGSize(width: spec.widthMM / 25.4, height: spec.heightMM / 25.4)]
        do {
            try await Task.detached { try ScanStore.write(pages: [sheet, photo], meta: meta, pageInches: inches) }.value
        } catch {
            model.errorText = "Could not save: \(error.localizedDescription)"
            return
        }
        store.reload()
        model.toast = "Saved · \(copies) photos on a 10×15 cm sheet"
        if let s = store.scans.first(where: { $0.id == meta.id }) { nav.path = [.scan(s)] } else { nav.path = [] }
    }
}

/// The system camera (front camera first) for a portrait.
struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        if UIImagePickerController.isCameraDeviceAvailable(.front) { c.cameraDevice = .front }
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onPhoto(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

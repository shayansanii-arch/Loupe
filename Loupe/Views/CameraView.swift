import SwiftUI

/// The full-screen scan flow: camera → corners → review (→ camera for more pages).
struct FlowView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    @State private var confirmCancel = false

    var body: some View {
        Group {
            switch model.current {
            case .camera(let p): CameraView(model: model, purpose: p, onCancel: requestCancel)
            case .corners(let t): CornerEditorView(model: model, target: t, onCancel: requestCancel)
            case .review: ReviewView(model: model, store: store, onCancel: requestCancel)
            case nil: Color.black.ignoresSafeArea()
            }
        }
        .confirmationDialog("Discard this scan?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Discard Scan", role: .destructive) { model.cancelFlow() }
                .accessibilityIdentifier("discardScan")
            Button("Keep Scanning", role: .cancel) {}
        } message: {
            Text("Pages you have not saved will be lost.")
        }
        .alert("Loupe", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK") { model.errorText = nil }
        } message: { Text(model.errorText ?? "") }
    }

    private func requestCancel() {
        if model.hasUnsavedPages {
            confirmCancel = true
        } else {
            model.cancelFlow()
        }
    }
}

// MARK: - Mode strip

/// Scrolling row of tools under the shutter; the chosen one is centred and yellow.
struct ModeStrip: View {
    let selected: CameraMode
    let onPick: (CameraMode) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(CameraMode.allCases) { m in
                        Button { onPick(m) } label: {
                            Text(m.rawValue.uppercased())
                                .font(.footnote.weight(.semibold)).tracking(0.6)
                                .foregroundStyle(m == selected ? Color.yellow : .white.opacity(0.85))
                                .padding(.horizontal, 12).frame(minHeight: 44)
                                .background(m == selected ? Capsule().fill(.white.opacity(0.14)) : nil)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(m)
                        .accessibilityIdentifier("mode.\(m.rawValue)")
                        .accessibilityAddTraits(m == selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 140)
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { withAnimation(.snappy) { proxy.scrollTo(selected, anchor: .center) } }
        }
        .frame(height: 48)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .accessibilityIdentifier("modeStrip")
    }
}

// MARK: - Camera

struct CameraView: View {
    @Bindable var model: ScanModel
    let purpose: CameraPurpose
    let onCancel: () -> Void
    @State private var showHelp = false

    var stepTitle: String {
        switch purpose {
        case .idFront: return "ID CARD · FRONT"
        case .idBack: return "ID CARD · BACK"
        case .page: return "PAGE \(model.pages.count + 1)"
        }
    }

    var hint: String {
        if purpose != .page { return "Fit the card inside the frame" }
        if model.pages.isEmpty, !model.mode.hint.isEmpty, model.liveQuad == nil || model.edgeMode == .manual {
            return model.mode.hint
        }
        if model.edgeMode == .manual { return "Take the photo, then set the corners yourself" }
        return model.liveQuad == nil ? "Point the camera at the page" : "Page found · tap the button"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack {
                    CameraPreview(session: model.camera.session)
                    if model.edgeMode == .auto {
                        LiveQuadOverlay(quad: model.liveQuad, aspect: model.liveFrameAspect)
                    }
                    if purpose != .page {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                            .aspectRatio(85.6 / 53.98, contentMode: .fit)
                            .padding(36)
                            .allowsHitTesting(false)
                    }
                    #if targetEnvironment(simulator)
                    Text("Simulator: a sample page is used").font(.footnote).foregroundStyle(.white.opacity(0.6))
                    #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                    // Swipe sideways to change mode, as in the Camera app.
                    guard abs(v.translation.width) > 60, abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                    let all = CameraMode.allCases
                    guard let i = all.firstIndex(of: model.mode) else { return }
                    let j = v.translation.width < 0 ? min(all.count - 1, i + 1) : max(0, i - 1)
                    withAnimation(.snappy) { model.switchMode(all[j]) }
                })
                bottomBar
            }
            if model.flash { Color.white.ignoresSafeArea().allowsHitTesting(false) }
            if model.busy { ProgressView().tint(.white).controlSize(.large) }
        }
        .statusBarHidden()
        .sheet(isPresented: $showHelp) { HelpSheet(kind: model.kind) }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            RoundButton(icon: "chevron.left", label: "Back", id: "back") { model.back() }
            Spacer()
            Menu {
                Picker("Flash", selection: $model.flashMode) {
                    ForEach(FlashMode.allCases) { m in Label(m.rawValue, systemImage: m.icon).tag(m) }
                }
                .pickerStyle(.inline)
            } label: {
                RoundIcon(icon: model.flashMode.icon, active: model.flashMode != .off)
            }
            .accessibilityLabel("Flash \(model.flashMode.rawValue)")
            .accessibilityIdentifier("flash")
            Menu {
                Picker("Edges", selection: $model.edgeMode) {
                    ForEach(EdgeMode.allCases) { m in
                        Label(m.rawValue, systemImage: m == .auto ? "viewfinder" : "hand.point.up.left").tag(m)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(model.edgeMode.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.edgeMode == .auto ? Color.yellow : .white)
                    .padding(.horizontal, 16).frame(height: 44)
                    .background(Capsule().fill(.black.opacity(0.45)))
                    .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 0.5))
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Edges \(model.edgeMode.rawValue)")
            .accessibilityIdentifier("edgeMode")
            RoundButton(icon: "questionmark", label: "Help", id: "help") { showHelp = true }
            Spacer()
            RoundButton(icon: "xmark", label: "Close", id: "close", action: onCancel)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        VStack(spacing: 14) {
            Text(hint)
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(.black.opacity(0.45)))
                .accessibilityIdentifier("cameraHint")
            if let tool = model.mode.tool, model.pages.isEmpty {
                Button { model.handoff = .pick(tool); model.cancelFlow() } label: {
                    Label("Use a saved scan", systemImage: "doc.on.doc")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(minHeight: 36)
                        .background(Capsule().fill(.white.opacity(0.16)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityIdentifier("useSavedScan")
            }
            Text(stepTitle)
                .font(.caption.weight(.semibold)).tracking(1.2)
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityIdentifier("stepTitle")
            HStack {
                Group {
                    if purpose == .page {
                        ImportPhotosButton(onPick: { d in Task { await model.importImages(d) } }) {
                            RoundIcon(icon: "photo.on.rectangle", size: 52)
                        }
                        .accessibilityLabel("Import Photos")
                        .accessibilityIdentifier("cameraImport")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 64, height: 64)
                Spacer()
                Button { Task { await model.capture() } } label: {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                        Circle().fill(.white).frame(width: 62, height: 62)
                    }
                    .frame(width: 80, height: 80)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel("Take Photo")
                .accessibilityIdentifier("shutter")
                Spacer()
                Group {
                    if let last = model.pages.last, purpose == .page {
                        Button { model.returnToReview() } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(decorative: last.flat, scale: 1).resizable().scaledToFill()
                                    .frame(width: 48, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 1.5))
                                Text("\(model.pages.count)")
                                    .font(.caption2.weight(.bold)).foregroundStyle(.black)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .background(Circle().fill(.white))
                                    .offset(x: 8, y: -8)
                            }
                            .frame(width: 64, height: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Pages, \(model.pages.count)")
                        .accessibilityIdentifier("pagesButton")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 64, height: 64)
            }
            .padding(.horizontal, 32)
            if model.pages.isEmpty && model.pending.isEmpty {
                ModeStrip(selected: model.mode) { m in withAnimation(.snappy) { model.switchMode(m) } }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 18)
    }
}

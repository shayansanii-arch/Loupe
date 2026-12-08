import SwiftUI

struct RootView: View {
    @State private var model = ScanModel()

    var body: some View {
        ZStack {
            switch model.step {
            case .setup: SetupView(model: model)
            case .overview: OverviewCaptureView(model: model)
            case .corners: CornerEditorView(model: model)
            case .overviewReview: OverviewReviewView(model: model)
            case .sweep: SweepView(model: model)
            case .stitching: StitchingView(model: model)
            case .result: ResultView(model: model)
            }
        }
        .alert("Loupe", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
    }
}

// MARK: - Setup

struct SetupView: View {
    @Bindable var model: ScanModel
    @State private var showIntro = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sweep Scan").font(.largeTitle.bold())
                        Text("A flatbed scanner made of your hand: one far photo for the shape, then close-up sweeps for the detail.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    Button { showIntro = true } label: {
                        Label("How it works", systemImage: "questionmark.circle")
                    }
                }
                Section("Mode") {
                    Picker("Mode", selection: $model.mode) {
                        ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(model.mode.subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Section("Paper") {
                    Picker("Paper size", selection: $model.paper) {
                        ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                    LabeledContent("Output", value: "\(Int(model.canvasDPI)) dpi · \(Int(model.canvasSize.width))×\(Int(model.canvasSize.height)) px")
                    if model.canvasDPI < model.mode.targetDPI {
                        Text("Capped at 60 MP for this prototype. Use a smaller paper size for full \(Int(model.mode.targetDPI)) dpi.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
                Section {
                    Button {
                        Task { await model.startOverview() }
                    } label: {
                        Label("Start scan", systemImage: "camera.viewfinder").font(.headline)
                    }
                    if !model.cameraAllowed {
                        Text("Camera access is off. Turn it on in Settings › Loupe.").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Loupe")
            .sheet(isPresented: $showIntro) { IntroSheet() }
            .onAppear {
                if !UserDefaults.standard.bool(forKey: "introSeen") {
                    showIntro = true
                    UserDefaults.standard.set(true, forKey: "introSeen")
                }
            }
        }
    }
}

/// Placeholder for the animated intro (Lottie/Rive later).
struct IntroSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                IntroRow(n: 1, icon: "viewfinder", title: "Overview photo",
                         text: "Hold the phone ~40 cm above the page, whole page in view, and take one photo. This is the map of the page.")
                IntroRow(n: 2, icon: "arrow.down.right.and.arrow.up.left", title: "Come closer",
                         text: "Start the sweep with the whole page in view, then move slowly closer until the dpi turns green.")
                IntroRow(n: 3, icon: "arrow.left.and.right", title: "Sweep line by line",
                         text: "Move slowly left-right, row by row, like a scanner. The map fills in green. Keep the phone flat; use the light if your shadow falls on the page.")
                IntroRow(n: 4, icon: "square.on.square", title: "Compare",
                         text: "Loupe stitches the close-ups onto the overview and shows them side by side with the single photo.")
            }
            .navigationTitle("How Sweep Scan works")
            .toolbar { Button("Got it") { dismiss() } }
        }
    }
}

struct IntroRow: View {
    let n: Int, icon: String, title: String, text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 34).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(n). \(title)").font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Overview

struct OverviewCaptureView: View {
    @Bindable var model: ScanModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            LiveQuadOverlay(quad: model.liveQuad, aspect: model.liveFrameAspect).ignoresSafeArea()
            VStack {
                HintBanner(text: model.liveQuad == nil
                           ? "Step 1 · Whole page in view, phone flat above it"
                           : "Page found · take the photo",
                           color: model.liveQuad == nil ? .blue : .green)
                Spacer()
                Text(model.cameraInfo).font(.caption2).foregroundStyle(.white.opacity(0.7))
                HStack {
                    Button("Cancel") { model.reset() }.foregroundStyle(.white)
                    Spacer()
                    Button {
                        Task { await model.captureOverview() }
                    } label: {
                        Circle().fill(.white).frame(width: 74, height: 74)
                            .overlay(Circle().stroke(.black.opacity(0.3), lineWidth: 3).padding(5))
                    }
                    .disabled(model.busy)
                    Spacer()
                    Color.clear.frame(width: 60, height: 1)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            if model.busy { ProgressView().tint(.white).scaleEffect(1.5) }
        }
    }
}

struct OverviewReviewView: View {
    @Bindable var model: ScanModel

    var body: some View {
        VStack(spacing: 16) {
            Text("Overview").font(.title2.bold()).padding(.top)
            if let img = model.overviewImage {
                Image(decorative: img, scale: 1).resizable().scaledToFit()
                    .border(.secondary)
                    .padding(.horizontal)
            }
            if !model.overviewFound {
                Text("Page edges were not found automatically. Check the corners, or retake on a darker background.")
                    .font(.footnote).foregroundStyle(.orange).padding(.horizontal)
            }
            Text("Single photo: \(Int(model.singleDPI)) dpi · target \(Int(model.mode.targetDPI)) dpi")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Button("Retake") { model.retakeOverview() }.buttonStyle(.bordered)
                Button("Edit corners") { model.editCorners() }.buttonStyle(.bordered)
                Button("Start sweep") { Task { await model.startSweep() } }.buttonStyle(.borderedProminent)
            }
            .padding(.bottom)
        }
    }
}

// MARK: - Sweep

struct SweepView: View {
    @Bindable var model: ScanModel

    var hintText: String {
        switch model.live.hint {
        case .findPage: return "Show the whole page first, then come closer slowly"
        case .comeCloser: return "Come closer"
        case .slowDown: return "Slower"
        case .holdSteady: return "Hold steady, focusing…"
        case .lost: return "Lost track. Move back a bit over an area you already scanned"
        case .good: return "Good. Sweep slowly, row by row"
        case .done: return "Page covered. Tap Done"
        }
    }

    var hintColor: Color {
        switch model.live.hint {
        case .good, .done: return .green
        case .lost: return .red
        case .findPage: return .blue
        default: return .orange
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            VStack(spacing: 10) {
                HintBanner(text: hintText, color: hintColor)
                HStack(alignment: .top) {
                    CoverageMap(live: model.live, aspect: model.canvasSize.width / model.canvasSize.height,
                                overview: model.overviewImage)
                        .frame(width: 120)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Stat(label: "dpi", value: model.live.dpi > 0 ? "\(Int(model.live.dpi))" : "–",
                             good: model.live.dpi >= 0.85 * model.mode.targetDPI)
                        Stat(label: "covered", value: "\(Int(model.live.coverage * 100))%", good: model.live.coverage > 0.9)
                        Stat(label: "frames", value: "\(model.live.keyframes)", good: true)
                        Text("\(Int(model.live.fps)) fps").font(.caption2).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .padding(.horizontal)
                Spacer()
                HStack {
                    Button("Cancel") { model.cancelSweep() }.foregroundStyle(.white)
                    Spacer()
                    Button {
                        model.toggleTorch()
                    } label: {
                        Image(systemName: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.title2).foregroundStyle(.white)
                            .padding(14).background(.white.opacity(0.15), in: Circle())
                    }
                    Spacer()
                    Button("Done") { Task { await model.finishSweep() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.live.keyframes == 0)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
    }
}

struct Stat: View {
    let label: String, value: String, good: Bool
    var body: some View {
        HStack(spacing: 4) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption)
        }
        .foregroundStyle(good ? .green : .white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.black.opacity(0.5), in: Capsule())
    }
}

struct HintBanner: View {
    let text: String, color: Color
    var body: some View {
        Text(text)
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(color.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            .padding(.top, 8)
            .animation(.easeInOut(duration: 0.2), value: text)
    }
}

/// Mini map of the page: green where close-ups were captured, white outline = current view.
struct CoverageMap: View {
    let live: SweepLive
    let aspect: CGFloat
    let overview: CGImage?

    var body: some View {
        Canvas { ctx, size in
            if let ov = overview {
                ctx.opacity = 0.55
                ctx.draw(Image(decorative: ov, scale: 1).resizable(), in: CGRect(origin: .zero, size: size))
                ctx.opacity = 1
            }
            let cw = size.width / CGFloat(live.gridW), ch = size.height / CGFloat(live.gridH)
            for (i, l) in live.levels.enumerated() where l > 0 {
                let r = CGRect(x: CGFloat(i % live.gridW) * cw, y: CGFloat(i / live.gridW) * ch, width: cw + 0.5, height: ch + 0.5)
                ctx.fill(Path(r), with: .color((l >= 1 ? Color.green : Color.yellow).opacity(0.55)))
            }
            if live.quad.count == 4 {
                var p = Path()
                p.move(to: CGPoint(x: live.quad[0].x * size.width, y: live.quad[0].y * size.height))
                for q in live.quad.dropFirst() { p.addLine(to: CGPoint(x: q.x * size.width, y: q.y * size.height)) }
                p.closeSubpath()
                ctx.stroke(p, with: .color(.white), lineWidth: 2)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .background(Color.black.opacity(0.4))
        .border(Color.white.opacity(0.6))
        .clipped()
    }
}

// MARK: - Stitching

struct StitchingView: View {
    @Bindable var model: ScanModel
    var body: some View {
        VStack(spacing: 16) {
            ProgressView(value: model.stitchProgress)
                .frame(width: 220)
            Text("Stitching \(model.live.keyframes) close-ups onto the overview…")
                .foregroundStyle(.secondary)
        }
    }
}

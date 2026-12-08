import SwiftUI

/// Multi-shot capture: a page map shows which part to photograph next; hints say where to move.
struct ShotsView: View {
    @Bindable var model: ScanModel
    let onCancel: () -> Void
    @State private var torch = false
    @State private var showIntro = false

    var hintColor: Color {
        if model.shotLive.aligned { return Brand.teal }
        return model.shotLive.located ? .orange : Brand.blue
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            if model.flash { Color.white.ignoresSafeArea().transition(.opacity) }
            VStack(spacing: 10) {
                TopBar(title: "Close-up \(model.shotTarget + 1) of \(model.shotStatus.count)",
                       subtitle: "\(model.shotsDone) done",
                       onBack: { model.back() }, onCancel: onCancel)
                HStack(alignment: .top) {
                    if let ov = model.flat[.page] {
                        ShotMap(overview: ov, plan: model.plan, status: model.shotStatus, thumbs: model.shotThumbs,
                                target: model.shotTarget, liveQuad: model.shotLive.located ? model.shotLive.quad : []) { i in
                            model.selectShot(i)
                        }
                        .frame(width: 128)
                    }
                    Spacer()
                    VStack(spacing: 10) {
                        GlassIconButton(icon: "questionmark") { showIntro = true }
                        GlassIconButton(icon: torch ? "flashlight.on.fill" : "flashlight.off.fill",
                                        tint: torch ? .yellow.opacity(0.6) : nil) {
                            torch.toggle(); model.camera.setTorch(torch)
                        }
                    }
                }
                .padding(.horizontal, 14)
                Spacer()
                HintPill(text: model.allShotsDone ? "All parts done · tap Stitch" : model.shotLive.hint,
                         icon: model.allShotsDone ? "checkmark.seal.fill" : model.shotLive.hintIcon,
                         color: model.allShotsDone ? Brand.teal : hintColor)
                HStack {
                    Button { model.setAuto(!model.autoCapture) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: model.autoCapture ? "a.circle.fill" : "a.circle").font(.title2)
                            Text(model.autoCapture ? "Auto" : "Manual").font(.caption2.bold())
                        }
                        .foregroundStyle(model.autoCapture ? Brand.teal : .white)
                        .frame(width: 60, height: 56)
                        .glass(RoundedRectangle(cornerRadius: 18), interactive: true)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    ShutterButton(disabled: model.busy) { Task { await model.captureShot() } }
                    Spacer()
                    Button { Task { await model.stitch() } } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "square.grid.2x2.fill").font(.title3)
                            Text("Stitch").font(.caption2.bold())
                        }
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 56)
                        .background(model.shotsDone > 0 ? AnyShapeStyle(Brand.gradient) : AnyShapeStyle(Color.white.opacity(0.15)),
                                    in: RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.shotsDone == 0 || model.shotStatus.contains(.placing))
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .glass(RoundedRectangle(cornerRadius: 34))
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.flash)
        .sheet(isPresented: $showIntro) { IntroSheet(kind: .detail) }
    }
}

/// The overview with the shot grid: green = done (with thumbnail), pulsing = next, white outline = camera now.
struct ShotMap: View {
    let overview: CGImage
    let plan: ShotPlan
    let status: [ShotStatus]
    let thumbs: [Int: CGImage]
    let target: Int
    let liveQuad: [CGPoint]
    let onSelect: (Int) -> Void
    @State private var pulse = false

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            let tw = s.width / CGFloat(plan.cols), th = s.height / CGFloat(plan.rows)
            ZStack(alignment: .topLeading) {
                Image(decorative: overview, scale: 1).resizable().frame(width: s.width, height: s.height).opacity(0.75)
                ForEach(0..<status.count, id: \.self) { i in
                    let r = CGRect(x: CGFloat(i % plan.cols) * tw, y: CGFloat(i / plan.cols) * th, width: tw, height: th)
                    ZStack {
                        switch status[i] {
                        case .done:
                            Rectangle().fill(Brand.teal.opacity(0.45))
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white).font(.caption)
                        case .placing:
                            Rectangle().fill(Color.yellow.opacity(0.35))
                            ProgressView().scaleEffect(0.6).tint(.white)
                        case .failed:
                            Rectangle().fill(Color.red.opacity(0.4))
                            Image(systemName: "arrow.counterclockwise").foregroundStyle(.white).font(.caption)
                        case .todo:
                            Rectangle().fill(.clear)
                        }
                        if i == target {
                            Rectangle().stroke(Color.white, lineWidth: 3).opacity(pulse ? 1 : 0.35)
                        } else {
                            Rectangle().stroke(Color.white.opacity(0.35), lineWidth: 1)
                        }
                    }
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                    .onTapGesture { onSelect(i) }
                }
                if liveQuad.count == 4 {
                    QuadShape(points: liveQuad.map { CGPoint(x: $0.x * s.width, y: $0.y * s.height) })
                        .stroke(Color.yellow, lineWidth: 2)
                }
            }
        }
        .aspectRatio(CGFloat(plan.canvasWidth / plan.canvasHeight), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.7), lineWidth: 1.5))
        .padding(5)
        .glass(RoundedRectangle(cornerRadius: 14))
        .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { pulse = true } }
    }
}

// MARK: - Intro cards (shown the first time each mode is used; "?" replays)

struct IntroSheet: View {
    let kind: ScanKind
    @Environment(\.dismiss) private var dismiss

    var title: String {
        switch kind {
        case .quick: return "Quick Scan"
        case .detail: return "Detail Scan"
        case .idCard: return "ID Card"
        }
    }
    var lines: [String] {
        switch kind {
        case .quick: return ["Hold the phone above the page. The edges turn green when found.",
                             "Fix the corners if needed, pick a filter, save."]
        case .detail: return ["First one photo of the whole page.",
                              "Then go closer: the map shows which part is next. Follow the arrows, hold still, it shoots by itself.",
                              "Loupe puts the close-ups together into one very sharp page."]
        case .idCard: return ["Photograph the front, then the back.",
                              "Both sides land on one page at real size, ready to print."]
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            IntroAnimation(kind: kind)
                .frame(height: 230)
                .frame(maxWidth: .infinity)
                .background(Brand.gradient, in: RoundedRectangle(cornerRadius: 28))
                .padding(.horizontal)
                .padding(.top, 24)
            Text(title).font(.title.bold())
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Brand.blue, in: Circle())
                        Text(l).font(.subheadline)
                    }
                }
            }
            .padding(.horizontal, 24)
            Spacer()
            PrimaryButton(title: "Got it") { dismiss() }.padding(.horizontal, 24).padding(.bottom, 12)
        }
        .presentationDetents([.large])
    }
}

/// Small looping illustration made with SwiftUI shapes (Reduce Motion shows a still frame).
struct IntroAnimation: View {
    let kind: ScanKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { tl in
            let t = reduceMotion ? 0.6 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4
            Canvas { ctx, size in
                switch kind {
                case .quick: drawQuick(ctx, size, t)
                case .detail: drawDetail(ctx, size, t)
                case .idCard: drawID(ctx, size, t)
                }
            }
        }
    }

    private func page(_ ctx: GraphicsContext, _ r: CGRect) {
        ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(.white))
        var y = r.minY + r.height * 0.12
        while y < r.maxY - r.height * 0.1 {
            ctx.fill(Path(roundedRect: CGRect(x: r.minX + r.width * 0.12, y: y, width: r.width * 0.7, height: 4), cornerRadius: 2),
                     with: .color(.gray.opacity(0.5)))
            y += r.height * 0.1
        }
    }

    private func phone(_ ctx: GraphicsContext, _ r: CGRect) {
        ctx.stroke(Path(roundedRect: r, cornerRadius: 14), with: .color(.white), lineWidth: 4)
        ctx.fill(Path(roundedRect: r.insetBy(dx: 4, dy: 4), cornerRadius: 11), with: .color(.white.opacity(0.12)))
    }

    private func drawQuick(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let pr = CGRect(x: s.width / 2 - 60, y: s.height / 2 - 78, width: 120, height: 156)
        page(ctx, pr)
        let k = min(1, max(0, (t - 0.25) / 0.3))
        let inset = (1 - k) * 30
        ctx.stroke(Path(roundedRect: pr.insetBy(dx: -inset - 4, dy: -inset - 4), cornerRadius: 6),
                   with: .color(Color(red: 0.3, green: 1, blue: 0.7).opacity(0.3 + 0.7 * k)), lineWidth: 4)
        if t > 0.6 && t < 0.68 { ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white.opacity(0.7))) }
    }

    private func drawDetail(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let pr = CGRect(x: s.width / 2 - 70, y: s.height / 2 - 90, width: 140, height: 180)
        page(ctx, pr)
        let tiles = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)]
        let step = Int(t * 4) % 4
        let local = (t * 4).truncatingRemainder(dividingBy: 1)
        for (i, p) in tiles.enumerated() where i < step || (i == step && local > 0.7) {
            ctx.fill(Path(CGRect(x: pr.minX + p.x * 70, y: pr.minY + p.y * 90, width: 70, height: 90)),
                     with: .color(Color(red: 0.3, green: 1, blue: 0.7).opacity(0.45)))
        }
        let from = step == 0 ? CGPoint(x: 0.5, y: 0.5) : tiles[step - 1]
        let to = tiles[step]
        let e = min(1, local / 0.6)
        let cx = pr.minX + (from.x + (to.x - from.x) * e) * 70 + 35
        let cy = pr.minY + (from.y + (to.y - from.y) * e) * 90 + 45
        phone(ctx, CGRect(x: cx - 44, y: cy - 58, width: 88, height: 116))
    }

    private func drawID(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let card = CGSize(width: 130, height: 82)
        let flip = t < 0.5 ? t / 0.5 : (t - 0.5) / 0.5
        let scaleX = abs(cos(flip * .pi))
        let r = CGRect(x: s.width / 2 - card.width * scaleX / 2, y: s.height / 2 - card.height / 2,
                       width: card.width * scaleX, height: card.height)
        ctx.fill(Path(roundedRect: r, cornerRadius: 8), with: .color(.white))
        if scaleX > 0.3 {
            let front = (t < 0.5) == (flip < 0.5)
            if front {
                ctx.fill(Path(ellipseIn: CGRect(x: r.minX + 10 * scaleX, y: r.minY + 18, width: 30 * scaleX, height: 36)),
                         with: .color(Brand.purple.opacity(0.6)))
            }
            for i in 0..<3 {
                ctx.fill(Path(CGRect(x: r.minX + (front ? 50 : 14) * scaleX, y: r.minY + 22 + Double(i) * 14,
                                     width: (front ? 64 : 100) * scaleX, height: 5)), with: .color(.gray.opacity(0.5)))
            }
        }
    }
}

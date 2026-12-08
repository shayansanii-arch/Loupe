import SwiftUI

/// Outline of the page found live in the camera preview.
struct LiveQuadOverlay: View {
    let quad: [CGPoint]?
    let aspect: CGFloat   // frame width / height

    var body: some View {
        GeometryReader { geo in
            let r = fitRect(aspect: aspect, in: geo.size)
            if let q = quad, q.count == 4 {
                let pts = q.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }
                ZStack {
                    QuadShape(points: pts).fill(Color.accentColor.opacity(0.18))
                    QuadShape(points: pts).stroke(Color.accentColor, lineWidth: 2)
                }
                .animation(.easeOut(duration: 0.12), value: pts.map { $0.x + $0.y * 7 })
            }
        }
        .allowsHitTesting(false)
    }
}

func fitRect(aspect: CGFloat, in size: CGSize) -> CGRect {
    guard aspect > 0, size.width > 0, size.height > 0 else { return .zero }
    if size.width / size.height > aspect {
        let w = size.height * aspect
        return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
    } else {
        let h = size.width / aspect
        return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
    }
}

struct QuadShape: Shape {
    var points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard points.count == 4 else { return p }
        p.move(to: points[0])
        for q in points.dropFirst() { p.addLine(to: q) }
        p.closeSubpath()
        return p
    }
}

/// Drag the 4 corners (or the 4 edges) of the page; a magnifier shows the spot under the finger.
struct CornerEditorView: View {
    @Bindable var model: ScanModel
    let target: CornerTarget
    let onCancel: () -> Void
    @State private var quad: [CGPoint] = []
    @State private var dragging: Int? = nil        // 0-3 corner, 4-7 edge
    @State private var dragStart: [CGPoint] = []
    @State private var finger: CGPoint = .zero

    var cap: Capture? { model.capture(for: target) }
    var isRecrop: Bool { if case .page = target { return true } else { return false } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    RoundButton(icon: "chevron.left", label: isRecrop ? "Back" : "Retake", id: "back") { model.back() }
                    Spacer()
                    VStack(spacing: 2) {
                        Text("Adjust Corners").font(.headline).foregroundStyle(.white)
                        Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.6))
                            .accessibilityIdentifier("cornersSubtitle")
                    }
                    Spacer()
                    RoundButton(icon: "xmark", label: "Close", id: "close", action: onCancel)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if let cap, quad.count == 4 {
                    GeometryReader { geo in
                        let r = fitRect(aspect: cap.size.width / cap.size.height, in: geo.size)
                        let k = r.width / cap.size.width       // view pt per photo px
                        let pts = quad.map { CGPoint(x: r.minX + $0.x * k, y: r.minY + $0.y * k) }
                        ZStack(alignment: .topLeading) {
                            Image(decorative: cap.preview, scale: 1).resizable()
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                            QuadShape(points: pts).fill(Color.accentColor.opacity(0.14))
                            QuadShape(points: pts).stroke(Color.accentColor, lineWidth: 2)
                            ForEach(0..<4, id: \.self) { i in
                                Circle().fill(.white).frame(width: 22, height: 22)
                                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                                    .shadow(radius: 2)
                                    .position(pts[i])
                            }
                            ForEach(0..<4, id: \.self) { i in
                                let a = pts[i], b = pts[(i + 1) % 4]
                                Capsule().fill(.white).frame(width: 26, height: 8)
                                    .overlay(Capsule().stroke(Color.accentColor, lineWidth: 2))
                                    .rotationEffect(.radians(atan2(b.y - a.y, b.x - a.x)))
                                    .position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                            }
                            if dragging != nil {
                                Magnifier(image: cap.preview, imageRect: r, point: finger, quad: pts)
                                    .position(x: finger.x < geo.size.width / 2 ? geo.size.width - 75 : 75, y: 75)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in drag(v, cap: cap, pts: pts, k: k, bounds: r) }
                            .onEnded { _ in dragging = nil })
                        .accessibilityIdentifier("cornerCanvas")
                    }
                    .padding(.horizontal, 16)
                } else {
                    Spacer()
                }

                HStack(spacing: 4) {
                    ToolbarItemButton(icon: "viewfinder", title: "Auto", id: "cornersAuto", tint: .white) {
                        if let d = cap?.detected { quad = d }
                    }
                    .disabled(cap?.detected == nil)
                    ToolbarItemButton(icon: "arrow.up.left.and.arrow.down.right", title: "Full", id: "cornersFull", tint: .white) {
                        if let c = cap { quad = c.full }
                    }
                    Spacer()
                    Button { Task { await model.confirmCorners(target, quad: quad) } } label: {
                        Text(isRecrop ? "Done" : "Next")
                            .font(.headline).foregroundStyle(.black)
                            .padding(.horizontal, 28).frame(height: 48)
                            .background(Capsule().fill(.white))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || quad.count != 4)
                    .accessibilityIdentifier("cornersDone")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            if model.busy { ProgressView().tint(.white).controlSize(.large) }
        }
        .statusBarHidden()
        .onAppear { quad = cap?.quad ?? [] }
        .onChange(of: target) { quad = cap?.quad ?? [] }
    }

    private var subtitle: String {
        guard let cap else { return "" }
        if model.edgeMode == .manual && !isRecrop && cap.detected == nil { return "Manual · drag the corners" }
        return cap.detected == nil ? "Edges not found · drag the corners" : "Drag a corner or an edge"
    }

    private func drag(_ v: DragGesture.Value, cap: Capture, pts: [CGPoint], k: CGFloat, bounds r: CGRect) {
        finger = v.location
        if dragging == nil {
            var best = 44.0 as CGFloat
            var pick: Int? = nil
            for i in 0..<4 {
                let d = hypot(pts[i].x - v.startLocation.x, pts[i].y - v.startLocation.y)
                if d < best { best = d; pick = i }
            }
            for i in 0..<4 {
                let a = pts[i], b = pts[(i + 1) % 4]
                let d = hypot((a.x + b.x) / 2 - v.startLocation.x, (a.y + b.y) / 2 - v.startLocation.y)
                if d < best { best = d; pick = 4 + i }
            }
            guard let p = pick else { return }
            dragging = p
            dragStart = quad
        }
        guard let d = dragging else { return }
        let dx = v.translation.width / k, dy = v.translation.height / k
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, 0), cap.size.width), y: min(max(p.y, 0), cap.size.height))
        }
        var q = dragStart
        if d < 4 {
            q[d] = clamp(CGPoint(x: dragStart[d].x + dx, y: dragStart[d].y + dy))
            finger = CGPoint(x: r.minX + q[d].x * k, y: r.minY + q[d].y * k)
        } else {
            let i = d - 4, j = (d - 3) % 4
            q[i] = clamp(CGPoint(x: dragStart[i].x + dx, y: dragStart[i].y + dy))
            q[j] = clamp(CGPoint(x: dragStart[j].x + dx, y: dragStart[j].y + dy))
        }
        quad = q
    }
}

/// Round zoomed view of the photo around `point`.
struct Magnifier: View {
    let image: CGImage
    let imageRect: CGRect
    let point: CGPoint
    let quad: [CGPoint]
    let zoom: CGFloat = 3
    let size: CGFloat = 130

    var body: some View {
        Canvas { ctx, _ in
            ctx.translateBy(x: size / 2 - point.x * zoom, y: size / 2 - point.y * zoom)
            ctx.scaleBy(x: zoom, y: zoom)
            ctx.draw(Image(decorative: image, scale: 1).resizable(), in: imageRect)
            ctx.stroke(QuadShape(points: quad).path(in: .zero), with: .color(.accentColor), lineWidth: 1 / zoom * 1.5)
        }
        .overlay(Image(systemName: "plus").foregroundStyle(.white).font(.title3.weight(.light)).shadow(radius: 1))
        .background(Color.black)
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(.white, lineWidth: 2))
        .shadow(radius: 6)
        .accessibilityIdentifier("magnifier")
    }
}

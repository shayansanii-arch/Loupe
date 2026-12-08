import SwiftUI

/// Green outline of the page detected live in the camera preview.
struct LiveQuadOverlay: View {
    let quad: [CGPoint]?
    let aspect: CGFloat   // frame width / height

    var body: some View {
        GeometryReader { geo in
            let r = fitRect(aspect: aspect, in: geo.size)
            if let q = quad, q.count == 4 {
                let pts = q.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }
                ZStack {
                    QuadShape(points: pts).fill(Color.green.opacity(0.22))
                    QuadShape(points: pts).stroke(Color.green, lineWidth: 2.5)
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
    let purpose: CameraPurpose
    let onCancel: () -> Void
    @State private var dragging: Int? = nil        // 0-3 corner, 4-7 edge
    @State private var dragStart: [CGPoint] = []
    @State private var finger: CGPoint = .zero

    var cap: Capture? { model.captures[purpose] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                TopBar(title: "Adjust edges", subtitle: cap?.detected == nil ? "Not found automatically · drag the corners" : "Drag a corner or an edge",
                       onBack: { model.back() }, onCancel: onCancel)
                if let cap {
                    GeometryReader { geo in
                        let r = fitRect(aspect: cap.size.width / cap.size.height, in: geo.size)
                        let k = r.width / cap.size.width       // view pt per photo px
                        let pts = cap.quad.map { CGPoint(x: r.minX + $0.x * k, y: r.minY + $0.y * k) }
                        ZStack(alignment: .topLeading) {
                            Image(decorative: cap.preview, scale: 1).resizable()
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                            QuadShape(points: pts).fill(Brand.teal.opacity(0.18))
                            QuadShape(points: pts).stroke(Brand.teal, lineWidth: 2.5)
                            ForEach(0..<4, id: \.self) { i in
                                Circle().fill(.white).frame(width: 24, height: 24)
                                    .overlay(Circle().stroke(Brand.teal, lineWidth: 4))
                                    .position(pts[i])
                            }
                            ForEach(0..<4, id: \.self) { i in
                                let a = pts[i], b = pts[(i + 1) % 4]
                                Capsule().fill(.white).frame(width: 30, height: 9)
                                    .overlay(Capsule().stroke(Brand.teal, lineWidth: 2.5))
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
                    }
                    .padding(.horizontal, 12)
                }
                HStack(spacing: 10) {
                    SmallGlassButton(title: "Retake", icon: "arrow.counterclockwise") { model.back() }
                    SmallGlassButton(title: "Auto", icon: "wand.and.stars") {
                        if let d = cap?.detected { model.setQuad(d, for: purpose) }
                    }
                    .disabled(cap?.detected == nil)
                    SmallGlassButton(title: "All", icon: "arrow.up.left.and.arrow.down.right") {
                        if let c = cap { model.setQuad(c.full, for: purpose) }
                    }
                    Button { Task { await model.confirmCorners(purpose) } } label: {
                        HStack { Text("Next"); Image(systemName: "chevron.right") }
                            .font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 18).frame(height: 46)
                            .background(Brand.gradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                }
                .padding(.bottom, 10)
            }
            if model.busy { ProgressView().tint(.white).scaleEffect(1.5) }
        }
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
            dragStart = cap.quad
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
        model.setQuad(q, for: purpose)
    }
}

struct SmallGlassButton: View {
    let title: String, icon: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.subheadline.weight(.semibold))
                Text(title).font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.4))
            .frame(width: 62, height: 50)
            .glass(RoundedRectangle(cornerRadius: 16), interactive: true)
        }
        .buttonStyle(.plain)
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
            ctx.stroke(QuadShape(points: quad).path(in: .zero), with: .color(.green), lineWidth: 1 / zoom * 1.5)
        }
        .overlay(Image(systemName: "plus").foregroundStyle(.green).font(.title3.weight(.light)))
        .background(Color.black)
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(.white, lineWidth: 3))
        .shadow(radius: 6)
    }
}

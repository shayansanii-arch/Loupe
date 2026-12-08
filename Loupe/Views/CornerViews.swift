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
    @State private var dragging: Int? = nil        // 0-3 corner, 4-7 edge
    @State private var dragStart: [CGPoint] = []
    @State private var finger: CGPoint = .zero

    var body: some View {
        VStack(spacing: 12) {
            Text("Adjust the corners").font(.title3.bold()).padding(.top, 8)
            Text(model.overviewFound ? "Drag a corner or an edge if the outline is not exact."
                                     : "Page not found automatically. Drag the corners onto the page.")
                .font(.footnote).foregroundStyle(model.overviewFound ? Color.secondary : Color.orange)
            if let img = model.photoPreview {
                GeometryReader { geo in
                    let r = fitRect(aspect: model.photoSize.width / model.photoSize.height, in: geo.size)
                    let k = r.width / model.photoSize.width       // view pt per photo px
                    let pts = model.quad.map { CGPoint(x: r.minX + $0.x * k, y: r.minY + $0.y * k) }
                    ZStack(alignment: .topLeading) {
                        Image(decorative: img, scale: 1).resizable()
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                        QuadShape(points: pts).fill(Color.green.opacity(0.15))
                        QuadShape(points: pts).stroke(Color.green, lineWidth: 2)
                        ForEach(0..<4, id: \.self) { i in
                            Circle().fill(Color.green).frame(width: 22, height: 22)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .position(pts[i])
                        }
                        ForEach(0..<4, id: \.self) { i in
                            let a = pts[i], b = pts[(i + 1) % 4]
                            Capsule().fill(Color.green).frame(width: 26, height: 8)
                                .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                                .rotationEffect(.radians(atan2(b.y - a.y, b.x - a.x)))
                                .position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                        }
                        if dragging != nil {
                            Magnifier(image: img, imageRect: r, point: finger, quad: pts)
                                .position(x: finger.x < geo.size.width / 2 ? geo.size.width - 75 : 75, y: 75)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in drag(v, pts: pts, k: k, bounds: r) }
                        .onEnded { _ in dragging = nil })
                }
                .padding(.horizontal, 12)
            }
            HStack(spacing: 10) {
                Button("Retake") { model.retakeOverview() }.buttonStyle(.bordered)
                Button("Auto") { if let d = model.detectedQuad { model.quad = d } }
                    .buttonStyle(.bordered).disabled(model.detectedQuad == nil)
                Button("Whole photo") { model.quad = model.fullQuad }.buttonStyle(.bordered)
                Button("Done") { Task { await model.applyCorners() } }
                    .buttonStyle(.borderedProminent).disabled(model.busy)
            }
            .padding(.bottom, 12)
        }
    }

    private func drag(_ v: DragGesture.Value, pts: [CGPoint], k: CGFloat, bounds r: CGRect) {
        finger = v.location
        if dragging == nil {
            // Pick the nearest corner or edge handle (within 44 pt).
            var best = 44.0 as CGFloat
            var pick: Int? = nil
            for i in 0..<4 {
                let d = hypot(pts[i].x - v.startLocation.x, pts[i].y - v.startLocation.y)
                if d < best { best = d; pick = i }
            }
            for i in 0..<4 {
                let a = pts[i], b = pts[(i + 1) % 4]
                let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let d = hypot(m.x - v.startLocation.x, m.y - v.startLocation.y)
                if d < best { best = d; pick = 4 + i }
            }
            guard let p = pick else { return }
            dragging = p
            dragStart = model.quad
        }
        guard let d = dragging else { return }
        let dx = v.translation.width / k, dy = v.translation.height / k
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, 0), model.photoSize.width), y: min(max(p.y, 0), model.photoSize.height))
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
        model.quad = q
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

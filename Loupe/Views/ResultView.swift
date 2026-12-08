import SwiftUI

/// Side-by-side loupe: the single overview photo vs the Sweep Scan result, same spot of the page.
struct ResultView: View {
    @Bindable var model: ScanModel
    @State private var focus = CGPoint(x: 0.5, y: 0.3)   // normalized page point
    @State private var cropInches: Double = 0.8

    var body: some View {
        if let r = model.result {
            ScrollView {
                VStack(spacing: 14) {
                    HStack(alignment: .top, spacing: 12) {
                        PagePicker(image: r.stitched, focus: $focus,
                                   regionFraction: CGSize(width: cropInches / model.paper.inches.width,
                                                          height: cropInches / model.paper.inches.width
                                                            * model.paper.inches.width / model.paper.inches.height))
                            .frame(width: 130)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Result").font(.title2.bold())
                            row("Single photo", "\(Int(r.singleDPI)) dpi")
                            row("Sweep close-ups", "\(Int(r.sweepDPI)) dpi")
                            row("Output", "\(Int(r.canvasDPI)) dpi")
                            row("Covered", "\(Int(r.coverage * 100))%")
                            row("Close-up frames", "\(r.keyframes)")
                            Text("Tap or drag on the page to move the loupe.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal)

                    HStack(spacing: 6) {
                        LoupeCrop(title: "Single photo", image: r.single, focus: focus, cropInches: cropInches,
                                  pageInches: model.paper.inches)
                        LoupeCrop(title: "Sweep Scan", image: r.stitched, focus: focus, cropInches: cropInches,
                                  pageInches: model.paper.inches)
                    }
                    .padding(.horizontal, 6)

                    VStack(alignment: .leading) {
                        Text("Loupe size: \(String(format: "%.2f", cropInches)) in (\(Int(cropInches * 25.4)) mm)")
                            .font(.caption)
                        Slider(value: $cropInches, in: 0.2...2.5)
                    }
                    .padding(.horizontal)

                    HStack {
                        ShareLink(item: r.stitchedURL) { Label("Share sweep", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                        ShareLink(item: r.singleURL) { Label("Single photo", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.bordered)
                    }
                    Text("Both files are also saved in Files › On My iPhone › Loupe.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("New scan") { model.reset() }.padding(.bottom, 30)
                }
                .padding(.top)
            }
        }
    }

    private func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a).foregroundStyle(.secondary); Spacer(); Text(b).monospacedDigit() }.font(.subheadline)
    }
}

struct PagePicker: View {
    let image: CGImage
    @Binding var focus: CGPoint
    let regionFraction: CGSize

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: s.width, height: s.height)
                Rectangle().stroke(.red, lineWidth: 2)
                    .frame(width: max(6, regionFraction.width * s.width), height: max(6, regionFraction.height * s.height))
                    .position(x: focus.x * s.width, y: focus.y * s.height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                focus = CGPoint(x: min(1, max(0, v.location.x / s.width)), y: min(1, max(0, v.location.y / s.height)))
            })
        }
        .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
        .border(.secondary)
    }
}

struct LoupeCrop: View {
    let title: String
    let image: CGImage
    let focus: CGPoint
    let cropInches: Double
    let pageInches: CGSize

    var crop: CGImage? {
        let ppi = Double(image.width) / Double(pageInches.width)
        let side = cropInches * ppi
        let cx = Double(focus.x) * Double(image.width), cy = Double(focus.y) * Double(image.height)
        let r = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return r.isEmpty ? nil : image.cropping(to: r)
    }

    var body: some View {
        VStack(spacing: 4) {
            if let c = crop {
                Image(decorative: c, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(1, contentMode: .fit)
                    .border(.secondary)
                Text("\(title) · \(c.width) px").font(.caption)
            }
        }
    }
}

import SwiftUI

/// Side-by-side loupe: the single overview photo vs the stitched Detail Scan, same spot of the page.
struct CompareView: View {
    @Bindable var model: ScanModel
    let onCancel: () -> Void
    @State private var focus = CGPoint(x: 0.5, y: 0.3)
    @State private var cropInches: Double = 0.8

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            if let r = model.detail {
                VStack(spacing: 0) {
                    TopBar(title: "Compare", subtitle: "\(r.placed) close-ups", onBack: { model.back() },
                           onCancel: onCancel, dark: false)
                    ScrollView {
                        VStack(spacing: 14) {
                            HStack(alignment: .top, spacing: 12) {
                                PagePicker(image: r.stitched, focus: $focus,
                                           regionFraction: CGSize(width: cropInches / model.pageInches.width,
                                                                  height: cropInches / model.pageInches.height))
                                    .frame(width: 120)
                                VStack(alignment: .leading, spacing: 8) {
                                    StatRow(label: "One photo", value: "\(Int(r.singleDPI)) dpi", color: .secondary)
                                    StatRow(label: "Close-ups", value: "\(Int(r.shotDPI)) dpi", color: Brand.teal)
                                    StatRow(label: "Output", value: "\(Int(r.canvasDPI)) dpi", color: Brand.blue)
                                    Text("Drag on the page to move the loupe.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal)
                            HStack(spacing: 8) {
                                LoupeCrop(title: "One photo", image: r.single, focus: focus, cropInches: cropInches,
                                          pageInches: model.pageInches, color: .gray)
                                LoupeCrop(title: "Detail Scan", image: r.stitched, focus: focus, cropInches: cropInches,
                                          pageInches: model.pageInches, color: Brand.teal)
                            }
                            .padding(.horizontal, 8)
                            VStack(alignment: .leading) {
                                Text("Loupe size: \(Int(cropInches * 25.4)) mm").font(.caption)
                                Slider(value: $cropInches, in: 0.2...2.5).tint(Brand.blue)
                            }
                            .padding(.horizontal)
                            PrimaryButton(title: "Continue · filters & save", icon: "wand.and.stars") {
                                model.editDetailResult()
                            }
                            .padding(.horizontal)
                            Button("Retake some close-ups") { model.back() }.padding(.bottom, 30)
                        }
                        .padding(.top, 8)
                    }
                }
            }
        }
    }
}

struct StatRow: View {
    let label: String, value: String, color: Color
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).bold().monospacedDigit().foregroundStyle(color)
        }
        .font(.subheadline)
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
                RoundedRectangle(cornerRadius: 3).stroke(Brand.pink, lineWidth: 2.5)
                    .frame(width: max(8, regionFraction.width * s.width), height: max(8, regionFraction.height * s.height))
                    .position(x: focus.x * s.width, y: focus.y * s.height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                focus = CGPoint(x: min(1, max(0, v.location.x / s.width)), y: min(1, max(0, v.location.y / s.height)))
            })
        }
        .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 3)
    }
}

struct LoupeCrop: View {
    let title: String
    let image: CGImage
    let focus: CGPoint
    let cropInches: Double
    let pageInches: CGSize
    let color: Color

    var crop: CGImage? {
        let ppi = Double(image.width) / Double(pageInches.width)
        let side = cropInches * ppi
        let cx = Double(focus.x) * Double(image.width), cy = Double(focus.y) * Double(image.height)
        let r = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return r.isEmpty ? nil : image.cropping(to: r)
    }

    var body: some View {
        VStack(spacing: 6) {
            if let c = crop {
                Image(decorative: c, scale: 1).resizable().interpolation(.medium)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(color, lineWidth: 2))
                Text("\(title) · \(c.width) px").font(.caption.weight(.semibold)).foregroundStyle(color)
            }
        }
    }
}

// MARK: - Edit: filters, rotate, category, save

struct EditView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            VStack(spacing: 10) {
                TopBar(title: "Edit", onBack: { model.back() }, onCancel: onCancel, dark: false)
                ZStack {
                    if let p = model.editPreview {
                        ZoomableImage(image: UIImage(cgImage: p))
                            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxHeight: .infinity)
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ScanFilter.allCases) { f in
                            Button { model.setFilter(f) } label: {
                                VStack(spacing: 4) {
                                    Group {
                                        if let t = model.filterThumbs[f] {
                                            Image(decorative: t, scale: 1).resizable().scaledToFill()
                                        } else {
                                            Rectangle().fill(.gray.opacity(0.2))
                                        }
                                    }
                                    .frame(width: 62, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10)
                                        .stroke(model.filter == f ? Brand.teal : .clear, lineWidth: 3))
                                    Text(f.rawValue).font(.caption2.weight(model.filter == f ? .bold : .regular))
                                        .foregroundStyle(model.filter == f ? Brand.teal : .primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                HStack(spacing: 10) {
                    Button { model.rotate() } label: { Label("Rotate", systemImage: "rotate.left") }
                        .buttonStyle(.bordered).tint(Brand.blue)
                    TextField("Title", text: $model.title)
                        .padding(.horizontal, 10).frame(height: 36)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ScanCategory.allCases) { c in
                            CategoryChip(title: c.rawValue, icon: c.icon, color: c.color, selected: model.category == c) {
                                model.category = c
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                PrimaryButton(title: model.busy ? "Saving…" : "Save", icon: "square.and.arrow.down.fill",
                              disabled: model.busy) {
                    Task { await model.save(store: store) }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
    }
}

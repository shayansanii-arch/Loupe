import SwiftUI

struct RootView: View {
    @State private var model = ScanModel()
    @State private var store = ScanStore()
    @State private var confirmCancel = false

    var body: some View {
        ZStack {
            HomeView(model: model, store: store)
            if let step = model.current {
                stepView(step)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }
            if let t = model.toast {
                VStack {
                    Spacer()
                    Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .glass(Capsule(), tint: Brand.teal.opacity(0.8))
                        .padding(.bottom, 120)
                }
                .transition(.opacity)
                .zIndex(2)
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(2.6))
                    model.toast = nil
                }
            }
        }
        .animation(.spring(duration: 0.35), value: model.path)
        .animation(.easeInOut, value: model.toast)
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-demoEdit") { model.openEditor(source: DebugDemo.page()) }
        }
        #endif
        .confirmationDialog("Cancel this scan?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Discard scan", role: .destructive) { model.cancelAll() }
            Button("Keep scanning", role: .cancel) {}
        } message: {
            Text("Photos taken in this scan will be removed.")
        }
        .alert("Loupe", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
    }

    @ViewBuilder
    private func stepView(_ step: Step) -> some View {
        let cancel = { confirmCancel = true }
        switch step {
        case .camera(let p): PageCameraView(model: model, purpose: p, onCancel: cancel)
        case .corners(let p): CornerEditorView(model: model, purpose: p, onCancel: cancel)
        case .shots: ShotsView(model: model, onCancel: cancel)
        case .stitching: StitchingView(model: model, onCancel: cancel)
        case .compare: CompareView(model: model, onCancel: cancel)
        case .edit: EditView(model: model, store: store, onCancel: cancel)
        case .viewer(let id): ScanViewer(model: model, store: store, id: id)
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    @State private var categoryFilter: ScanCategory? = nil
    @State private var showDetailSetup = false
    @State private var showCustomPaper = false

    var filtered: [SavedScan] {
        store.scans.filter { categoryFilter == nil || $0.category == categoryFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                VStack(spacing: 12) {
                    ModeCard(title: "Quick Scan", subtitle: "One photo · auto edges · filters",
                             icon: "doc.viewfinder.fill", gradient: Brand.cool) {
                        Task { await model.start(.quick) }
                    }
                    ModeCard(title: "Detail Scan", subtitle: "\(model.shotCols * model.shotRows) close photos, stitched · up to \(Int(model.targetDPI)) dpi",
                             icon: "square.grid.2x2.fill", gradient: Brand.violet) {
                        showDetailSetup = true
                    }
                    ModeCard(title: "ID Card", subtitle: "Front + back on one page, real size",
                             icon: "person.text.rectangle.fill", gradient: Brand.warm) {
                        Task { await model.start(.idCard) }
                    }
                }
                .padding(.horizontal)

                paperRow.padding(.horizontal)

                library
            }
            .padding(.bottom, 40)
        }
        .background(Color(.systemGroupedBackground))
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $showDetailSetup) {
            DetailSetupSheet(model: model) {
                showDetailSetup = false
                Task { await model.start(.detail) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showCustomPaper) { CustomPaperSheet(model: model) }
    }

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Brand.gradient
                .overlay(
                    Circle().fill(.white.opacity(0.12)).frame(width: 260).offset(x: 180, y: -60), alignment: .topLeading)
                .overlay(
                    Circle().fill(Brand.pink.opacity(0.35)).frame(width: 180).blur(radius: 30).offset(x: -40, y: 40), alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass.circle.fill").font(.system(size: 34))
                    Text("Loupe").font(.system(size: 38, weight: .heavy, design: .rounded))
                }
                Text("Scan sharper than a photo. Offline, private.")
                    .font(.subheadline).opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.bottom, 22)
        }
        .frame(height: 210)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32))
    }

    private var paperRow: some View {
        HStack {
            Label("Paper", systemImage: "doc.plaintext").font(.subheadline.weight(.semibold))
            Spacer()
            Menu {
                ForEach(model.allPapers) { p in
                    Button(p.label) { model.paper = p }
                }
                Divider()
                Button("Custom size…", systemImage: "plus") { showCustomPaper = true }
            } label: {
                HStack(spacing: 4) {
                    Text(model.paper.isAuto ? "Auto" : model.paper.name)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Brand.blue.opacity(0.12), in: Capsule())
                .foregroundStyle(Brand.blue)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("My scans").font(.title2.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    CategoryChip(title: "All", icon: "square.stack.fill", color: Brand.blue,
                                 count: store.scans.count, selected: categoryFilter == nil) { categoryFilter = nil }
                    ForEach(ScanCategory.allCases) { c in
                        CategoryChip(title: c.rawValue, icon: c.icon, color: c.color,
                                     count: store.scans.filter { $0.category == c }.count,
                                     selected: categoryFilter == c) { categoryFilter = c }
                    }
                }
                .padding(.horizontal)
            }
            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                    Text(store.scans.isEmpty ? "No scans yet. Start with Quick Scan." : "Nothing in this category yet.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 30)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(filtered) { s in
                        ScanTile(scan: s, thumb: store.thumbURL(s))
                            .onTapGesture { model.push(.viewer(s.id)) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct ModeCard: View {
    let title: String, subtitle: String, icon: String
    let gradient: LinearGradient
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(gradient, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }
}

struct CategoryChip: View {
    let title: String, icon: String, color: Color
    var count: Int = 0
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.caption)
                Text(title).font(.subheadline.weight(.semibold))
                if count > 0 { Text("\(count)").font(.caption2.bold()).opacity(0.7) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(selected ? .white : color)
            .background(selected ? AnyShapeStyle(color) : AnyShapeStyle(color.opacity(0.13)), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ScanTile: View {
    let scan: SavedScan
    let thumb: URL
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                if let ui = UIImage(contentsOfFile: thumb.path) {
                    Image(uiImage: ui).resizable().scaledToFill()
                        .frame(height: 170).frame(maxWidth: .infinity).clipped()
                } else {
                    Rectangle().fill(.gray.opacity(0.2)).frame(height: 170)
                }
                Image(systemName: scan.category.icon).font(.caption.bold()).foregroundStyle(.white)
                    .padding(6).background(scan.category.color, in: Circle()).padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(scan.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text("\(scan.date.formatted(date: .abbreviated, time: .shortened)) · \(scan.dpi) dpi")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

struct DetailSetupSheet: View {
    @Bindable var model: ScanModel
    let onStart: () -> Void
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("First one photo of the whole page, then \(model.shotCols * model.shotRows) close-ups. Loupe shows you where each close-up goes and takes it automatically when you are in place.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("Close-up photos") {
                    Picker("Grid", selection: Binding(get: { "\(model.shotCols)x\(model.shotRows)" }, set: { v in
                        let p = v.split(separator: "x").compactMap { Int($0) }
                        model.shotCols = p[0]; model.shotRows = p[1]
                    })) {
                        Text("4 (2×2)").tag("2x2")
                        Text("6 (2×3)").tag("2x3")
                        Text("9 (3×3)").tag("3x3")
                    }
                    .pickerStyle(.segmented)
                    Toggle("Macro lens (paper texture)", isOn: $model.macro)
                    Toggle("Take photos automatically", isOn: $model.autoCapture)
                }
                Section("Paper") {
                    Picker("Paper", selection: $model.paper) {
                        ForEach(model.allPapers) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Output", value: "up to \(Int(model.canvasDPI)) dpi")
                }
                Section {
                    PrimaryButton(title: "Start Detail Scan", icon: "camera.fill", action: onStart)
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Detail Scan")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct CustomPaperSheet: View {
    @Bindable var model: ScanModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var w = 210.0
    @State private var h = 297.0
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (optional)", text: $name)
                HStack { Text("Width"); Spacer(); TextField("mm", value: $w, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90); Text("mm") }
                HStack { Text("Height"); Spacer(); TextField("mm", value: $h, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90); Text("mm") }
            }
            .navigationTitle("Custom paper size")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { model.addCustomPaper(name: name, w: w, h: h); dismiss() }
                        .disabled(w < 10 || h < 10 || w > 1500 || h > 1500)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Page camera

struct PageCameraView: View {
    @Bindable var model: ScanModel
    let purpose: CameraPurpose
    let onCancel: () -> Void
    @State private var torch = false
    @State private var showIntro = false

    var title: String {
        switch purpose {
        case .page: return model.kind == .detail ? "Detail Scan · 1" : "Quick Scan"
        case .idFront: return "ID card · front"
        case .idBack: return "ID card · back"
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            LiveQuadOverlay(quad: model.liveQuad, aspect: model.liveFrameAspect).ignoresSafeArea()
            if model.flash { Color.white.ignoresSafeArea().transition(.opacity) }
            VStack(spacing: 12) {
                TopBar(title: title, subtitle: model.kind == .detail ? "Whole page first" : nil,
                       onBack: { model.back() }, onCancel: onCancel)
                HintPill(text: model.liveQuad == nil
                         ? (purpose == .page ? "Fit the whole page in view" : "Fit the card in view")
                         : "Found · take the photo",
                         icon: model.liveQuad == nil ? "viewfinder" : "checkmark.circle.fill",
                         color: model.liveQuad == nil ? Brand.blue : Brand.teal)
                HStack {
                    Spacer()
                    GlassIconButton(icon: "questionmark") { showIntro = true }
                }
                .padding(.horizontal, 14)
                Spacer()
                HStack {
                    GlassIconButton(icon: torch ? "flashlight.on.fill" : "flashlight.off.fill",
                                    tint: torch ? .yellow.opacity(0.6) : nil) {
                        torch.toggle(); model.camera.setTorch(torch)
                    }
                    Spacer()
                    ShutterButton(disabled: model.busy) { Task { await model.capturePage() } }
                    Spacer()
                    Text(model.kind == .idCard ? "ID" : (model.paper.isAuto ? "Auto" : model.paper.name))
                        .font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .glass(Circle())
                }
                .padding(.horizontal, 28).padding(.vertical, 14)
                .glass(RoundedRectangle(cornerRadius: 34))
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if model.busy { ProgressView().tint(.white).scaleEffect(1.6) }
        }
        .animation(.easeOut(duration: 0.12), value: model.flash)
        .sheet(isPresented: $showIntro) { IntroSheet(kind: model.kind) }
        .onAppear {
            // First time in each mode: show its intro card.
            let key = "intro-\(model.kind.rawValue)"
            if purpose != .idBack && !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                showIntro = true
            }
        }
    }
}

// MARK: - Stitching

struct StitchingView: View {
    @Bindable var model: ScanModel
    let onCancel: () -> Void
    var body: some View {
        ZStack {
            Brand.gradient.ignoresSafeArea()
            VStack {
                TopBar(title: "Stitching", onBack: { model.back() }, onCancel: onCancel)
                Spacer()
                VStack(spacing: 18) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 10)
                        Circle().trim(from: 0, to: max(0.03, model.stitchProgress))
                            .stroke(.white, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeInOut, value: model.stitchProgress)
                        Image(systemName: "square.grid.2x2.fill").font(.system(size: 40)).foregroundStyle(.white)
                    }
                    .frame(width: 130, height: 130)
                    Text("Putting \(model.shotsDone) close-ups together…").font(.headline).foregroundStyle(.white)
                }
                Spacer()
            }
        }
    }
}

// MARK: - Saved scan viewer

struct ScanViewer: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    let id: UUID
    @State private var confirmDelete = false
    @State private var title = ""
    @State private var category: ScanCategory = .document

    var body: some View {
        if let s = store.scans.first(where: { $0.id == id }) {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                VStack(spacing: 12) {
                    TopBar(title: s.category.rawValue, onBack: { model.back() }, onCancel: { model.cancelAll() }, dark: false)
                    if let ui = UIImage(contentsOfFile: store.imageURL(s).path) {
                        ZoomableImage(image: ui)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .padding(.horizontal)
                    }
                    VStack(spacing: 10) {
                        TextField("Title", text: $title, onCommit: { store.rename(s, title: title, category: category) })
                            .font(.headline)
                            .padding(10).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(ScanCategory.allCases) { c in
                                    CategoryChip(title: c.rawValue, icon: c.icon, color: c.color, selected: category == c) {
                                        category = c
                                        store.rename(s, title: title, category: c)
                                    }
                                }
                            }
                        }
                        HStack(spacing: 10) {
                            ShareLink(item: store.pdfURL(s)) { Label("PDF", systemImage: "doc.richtext").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).tint(Brand.blue)
                            ShareLink(item: store.imageURL(s)) { Label("JPEG", systemImage: "photo").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).tint(Brand.teal)
                            Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                                .buttonStyle(.bordered)
                        }
                        Text("\(s.widthPx)×\(s.heightPx) px · \(s.dpi) dpi · \(s.paper)").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            }
            .onAppear { title = s.title; category = s.category }
            .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { store.delete(s); model.back() }
            } message: { Text("The image and PDF will be removed from this iPhone.") }
        } else {
            Color.clear.onAppear { model.back() }
        }
    }
}

/// Pinch to zoom, drag to pan.
struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    var body: some View {
        Image(uiImage: image).resizable().scaledToFit()
            .scaleEffect(scale).offset(offset)
            .gesture(MagnifyGesture()
                .onChanged { v in scale = max(1, min(8, base * v.magnification)) }
                .onEnded { _ in base = scale; if scale == 1 { offset = .zero; baseOffset = .zero } })
            .simultaneousGesture(DragGesture()
                .onChanged { v in if scale > 1 { offset = CGSize(width: baseOffset.width + v.translation.width, height: baseOffset.height + v.translation.height) } }
                .onEnded { _ in baseOffset = offset })
            .onTapGesture(count: 2) { withAnimation { scale = scale > 1 ? 1 : 3; base = scale; if scale == 1 { offset = .zero; baseOffset = .zero } } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}

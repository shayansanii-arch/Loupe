import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct RootView: View {
    @State private var model = ScanModel()
    @State private var store = ScanStore()

    var body: some View {
        HomeView(model: model, store: store)
            .fullScreenCover(isPresented: Binding(get: { model.isScanning }, set: { if !$0 { model.cancelFlow() } })) {
                FlowView(model: model, store: store)
            }
    }
}

// MARK: - Home

struct HomeView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    @State private var query = ""
    @State private var filter: ScanCategory? = nil
    @State private var showFiles = false
    @State private var ocrJob: OCRJob?
    @State private var nav = Nav()

    struct OCRJob: Identifiable { let id = UUID(); let images: [Data] }

    var shown: [SavedScan] {
        store.scans.filter { s in
            (query.isEmpty ? (filter == nil || s.category == filter) : true) && store.matches(s, query: query)
        }
    }

    var body: some View {
        NavigationStack(path: $nav.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if query.isEmpty { tools }
                    recents
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Loupe")
            .searchable(text: $query, prompt: "Search titles and text")
            .navigationDestination(for: Route.self) { r in
                switch r {
                case .scan(let s): ViewerView(scan: s, store: store)
                case .tools: ToolsView(model: model, store: store, onImportFiles: importFiles)
                case .pages(let s, let m): PageEditorView(scan: s, mode: m, store: store, model: model)
                case .merge: MergeView(store: store, model: model)
                case .sign(let s): SignView(scan: s, store: store, model: model)
                }
            }
            .overlay(alignment: .bottom) { if query.isEmpty { cameraButton } }
            .overlay(alignment: .top) {
                if let t = model.toast {
                    Toast(text: t).padding(.top, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task {
                            try? await Task.sleep(for: .seconds(2.5))
                            withAnimation { model.toast = nil }
                        }
                }
            }
            .overlay { if model.busy && !model.isScanning { ProgressView().controlSize(.large) } }
            .animation(.default, value: model.toast)
        }
        .environment(nav)
        .sheet(item: $nav.picking) { tool in
            ScanPicker(tool: tool, store: store) { s in
                // Let the picker close before pushing or presenting the tool.
                Task { try? await Task.sleep(for: .milliseconds(350)); nav.open(tool, on: s) }
            }
        }
        .sheet(item: $nav.sheet) { sh in
            switch sh {
            case .lock(let s): LockSheet(scan: s)
            case .compress(let s): CompressSheet(scan: s)
            case .text(let s): TextSheet(title: s.title) { await store.recognizeText(s) }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await model.importFiles(urls) } }
        }
        .sheet(item: $ocrJob) { job in
            TextSheet(title: "Text") {
                await Task.detached {
                    TextRecognizer.recognize(job.images.compactMap { UIImage(data: $0)?.cgImage })
                }.value
            }
        }
        .alert("Loupe", isPresented: Binding(get: { model.errorText != nil && !model.isScanning },
                                              set: { if !$0 { model.errorText = nil } })) {
            Button("OK") { model.errorText = nil }
        } message: { Text(model.errorText ?? "") }
    }

    // MARK: Tools

    private func importFiles() {
        #if DEBUG
        if ScanModel.testImport { Task { await model.importFiles([ScanModel.samplePDF(pages: 3)]) }; return }
        #endif
        showFiles = true
    }

    private var tools: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: 4), spacing: 18) {
            Button { Task { await model.startScan(.scan) } } label: { ToolTile(icon: "doc.viewfinder", title: "Scan") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.scan")
            Button { Task { await model.startScan(.idCard) } } label: { ToolTile(icon: "person.text.rectangle", title: "ID Card") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.id")
            ImportPhotosButton(onPick: { d in Task { await model.importImages(d) } }) {
                ToolTile(icon: "photo.on.rectangle", title: "Photos")
            }
            .accessibilityIdentifier("tool.photos")
            Button(action: importFiles) { ToolTile(icon: "folder", title: "Files") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.files")
            ImportPhotosButton(onPick: { d in ocrJob = OCRJob(images: d) }) {
                ToolTile(icon: "text.viewfinder", title: "Text")
            }
            .accessibilityIdentifier("tool.text")
            Button { nav.path.append(.merge) } label: { ToolTile(icon: "rectangle.stack.badge.plus", title: "Merge") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.merge")
            Button { nav.picking = .sign } label: { ToolTile(icon: "signature", title: "Sign") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.sign")
            Button { nav.path.append(.tools) } label: { ToolTile(icon: "square.grid.2x2", title: "All Tools") }
                .buttonStyle(.plain).accessibilityIdentifier("tool.all")
        }
    }

    // MARK: Recents

    @ViewBuilder private var recents: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(query.isEmpty ? "Recents" : "Results")
                .font(.title3.weight(.semibold))
            if query.isEmpty, Set(store.scans.map(\.category)).count > 1 {
                categoryChips
            }
            if shown.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: query.isEmpty ? "doc.text.magnifyingglass" : "magnifyingglass")
                        .font(.largeTitle).foregroundStyle(.tertiary)
                    Text(query.isEmpty ? "No scans yet" : "No results").font(.headline)
                    Text(query.isEmpty ? "Tap the camera to scan your first page." : "Nothing matches “\(query)”.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .accessibilityIdentifier("emptyState")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                        ScanRow(scan: s, store: store, onText: { ocrScan = s })
                        if i < shown.count - 1 { Divider().padding(.leading, 78) }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .sheet(item: $ocrScan) { s in
            TextSheet(title: s.title) { await store.recognizeText(s) }
        }
    }

    @State private var ocrScan: SavedScan?

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(nil, "All")
                ForEach(ScanCategory.allCases.filter { c in store.scans.contains { $0.category == c } }) { c in
                    chip(c, c.rawValue)
                }
            }
        }
    }

    private func chip(_ c: ScanCategory?, _ title: String) -> some View {
        let on = filter == c
        return Button { filter = c } label: {
            Text(title).font(.subheadline.weight(on ? .semibold : .regular))
                .foregroundStyle(on ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 14).frame(height: 32)
                .background(on ? Color.primary : Color(.secondarySystemGroupedBackground), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chip.\(title)")
    }

    private var cameraButton: some View {
        Button { Task { await model.startScan(.scan) } } label: {
            Image(systemName: "camera.fill")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Color(.systemBackground))
                .frame(width: 68, height: 68)
                .background(Circle().fill(Color.primary))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scan")
        .accessibilityIdentifier("cameraButton")
        .padding(.bottom, 24)
    }
}

struct ToolTile: View {
    let icon: String
    let title: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 56, height: 56)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            Text(title).font(.caption).foregroundStyle(.primary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Photo library picker. In UI tests (`-testImport`) it adds two sample photos instead.
struct ImportPhotosButton<L: View>: View {
    let onPick: ([Data]) -> Void
    @ViewBuilder let label: () -> L
    @State private var items: [PhotosPickerItem] = []

    var body: some View {
        #if DEBUG
        if ScanModel.testImport {
            Button { onPick(ScanModel.samplePhotos(2)) } label: { label() }.buttonStyle(.plain)
        } else { picker }
        #else
        picker
        #endif
    }

    private var picker: some View {
        PhotosPicker(selection: $items, maxSelectionCount: 30, selectionBehavior: .ordered, matching: .images) { label() }
            .buttonStyle(.plain)
            .onChange(of: items) { _, new in
                guard !new.isEmpty else { return }
                Task {
                    var datas = [Data]()
                    for it in new { if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) } }
                    items = []
                    onPick(datas)
                }
            }
    }
}

struct ScanRow: View {
    let scan: SavedScan
    let store: ScanStore
    let onText: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.scan(scan)) {
                HStack(spacing: 12) {
                    Thumb(url: store.thumbURL(scan))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scan.title).font(.body).lineLimit(1).foregroundStyle(.primary)
                        Text("\(scan.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())) · \(scan.pageCount) page\(scan.pageCount == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("pageCount")
                        Text(scan.category.rawValue).font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("scanRow")
            ShareLink(item: store.sharePDF(scan)) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body).frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("rowShare")
            Menu {
                Button { onText() } label: { Label("Extract Text", systemImage: "text.viewfinder") }
                ShareLink(items: store.pageURLs(scan)) { Label("Share Images", systemImage: "photo.on.rectangle") }
                Button(role: .destructive) { store.delete(scan) } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body).frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("rowMore")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 8)
    }
}

struct Thumb: View {
    let url: URL
    var body: some View {
        Group {
            if let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Color(.tertiarySystemFill)
            }
        }
        .frame(width: 48, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(.separator), lineWidth: 0.5))
    }
}

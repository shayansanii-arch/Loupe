import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct RootView: View {
    @State private var model = ScanModel()
    @State private var store = ScanStore()
    @State private var nav = Nav()
    @State private var showFiles = false
    @AppStorage("welcomed") private var welcomed = false

    var body: some View {
        TabView(selection: $nav.tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $nav.homePath) {
                    HomeView(model: model, store: store, importFiles: importFiles)
                        .routes(model: model, store: store, importFiles: importFiles)
                }
            }
            Tab("Files", systemImage: "folder", value: AppTab.files) {
                NavigationStack(path: $nav.filesPath) {
                    FilesView(store: store)
                        .routes(model: model, store: store, importFiles: importFiles)
                }
            }
            Tab("Tools", systemImage: "square.grid.2x2", value: AppTab.tools) {
                NavigationStack(path: $nav.toolsPath) {
                    ToolsView(model: model, store: store, onImportFiles: importFiles)
                        .routes(model: model, store: store, importFiles: importFiles)
                }
            }
        }
        .environment(nav)
        .overlay(alignment: .top) {
            if let t = model.toast {
                Toast(text: t).padding(.top, 52)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: t) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { model.toast = nil }
                    }
            }
        }
        .overlay(alignment: .bottom) {
            // The main action, always in the same place on the three main pages.
            if nav.path.isEmpty && !model.isScanning {
                Button { Task { await model.startScan(.scan) } } label: {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(Color.accentColor.gradient))
                        .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 3))
                        .shadow(color: Color.accentColor.opacity(0.35), radius: 10, y: 4)
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Scan")
                .accessibilityIdentifier("cameraButton")
                .padding(.bottom, 66)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.snappy, value: nav.path.isEmpty)
        .overlay { if model.busy && !model.isScanning { ProgressView().controlSize(.large) } }
        .animation(.default, value: model.toast)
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
        .alert("Loupe", isPresented: Binding(get: { model.errorText != nil && !model.isScanning },
                                              set: { if !$0 { model.errorText = nil } })) {
            Button("OK") { model.errorText = nil }
        } message: { Text(model.errorText ?? "") }
        .fullScreenCover(isPresented: Binding(get: { model.isScanning }, set: { if !$0 { model.cancelFlow() } })) {
            FlowView(model: model, store: store)
        }
        .onChange(of: model.handoff) { _, h in
            guard let h else { return }
            model.handoff = nil
            // Let the camera close first.
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                switch h {
                case .idPhoto: nav.path.append(.idPhoto)
                case .pick(let t): nav.picking = t
                case .open(let t, let id): if let s = store.scans.first(where: { $0.id == id }) { nav.open(t, on: s) }
                }
            }
        }
        .sheet(isPresented: Binding(get: { !welcomed && !Self.uiTesting }, set: { if !$0 { welcomed = true } })) {
            WelcomeSheet { welcomed = true }
        }
    }

    static var uiTesting: Bool { ProcessInfo.processInfo.arguments.contains("-uiTesting") }

    private func importFiles() {
        #if DEBUG
        if ScanModel.testImport { Task { await model.importFiles([ScanModel.samplePDF(pages: 3)]) }; return }
        #endif
        showFiles = true
    }
}

extension View {
    /// Every screen a tab can push.
    func routes(model: ScanModel, store: ScanStore, importFiles: @escaping () -> Void) -> some View {
        navigationDestination(for: Route.self) { r in
            Group {
                switch r {
            case .scan(let s):
                // Saved Word and Excel files open straight in their editor.
                if s.kind == "word" { WordEditorView(scan: s, store: store) }
                else if s.kind == "excel" { ExcelEditorView(scan: s, store: store) }
                else { ViewerView(scan: s, store: store) }
            case .tools: ToolsView(model: model, store: store, onImportFiles: importFiles)
            case .pages(let s, let m): PageEditorView(scan: s, mode: m, store: store, model: model)
            case .merge: MergeView(store: store, model: model)
            case .sign(let s): SignView(scan: s, store: store, model: model)
            case .convert(let s, .word): WordEditorView(scan: s, store: store)
            case .convert(let s, .excel): ExcelEditorView(scan: s, store: store)
            case .translate(let s): TranslateView(scan: s, store: store)
            case .idPhoto: IDPhotoView(store: store, model: model)
            }
            }
            .toolbar(.hidden, for: .tabBar)   // inner screens get the whole height
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    let importFiles: () -> Void
    @Environment(Nav.self) private var nav
    @State private var query = ""
    @State private var ocrJob: OCRJob?
    @State private var ocrScan: SavedScan?
    @FocusState private var searching: Bool

    struct OCRJob: Identifiable { let id = UUID(); let images: [Data] }

    var shown: [SavedScan] {
        query.isEmpty ? Array(store.scans.prefix(5)) : store.scans.filter { store.matches($0, query: query) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                searchField
                if query.isEmpty {
                    scanCard
                    tools
                }
                recents
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 96)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(.systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $ocrJob) { job in
            TextSheet(title: "Text") {
                await Task.detached {
                    TextRecognizer.recognize(job.images.compactMap { UIImage(data: $0)?.cgImage })
                }.value
            }
        }
        .sheet(item: $ocrScan) { s in
            TextSheet(title: s.title) { await store.recognizeText(s) }
        }
    }

    // MARK: Header

    private var pageTotal: Int { store.scans.reduce(0) { $0 + $1.pageCount } }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.viewfinder.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 0) {
                Text("Loupe").font(.title2.weight(.bold))
                Text(store.scans.isEmpty ? "Private scanner · works offline"
                     : "\(store.scans.count) document\(store.scans.count == 1 ? "" : "s") · \(pageTotal) page\(pageTotal == 1 ? "" : "s") on this iPhone")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("libraryStats")
            }
            Spacer()
        }
        .padding(.top, 6)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search titles and text", text: $query)
                .focused($searching)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("homeSearch")
            if !query.isEmpty {
                Button { query = ""; searching = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Scan card

    private var scanCard: some View {
        Button { Task { await model.startScan(.scan) } } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scan a document").font(.title3.weight(.semibold))
                    Text("Edges, straightening and text are done for you")
                        .font(.subheadline).opacity(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill").font(.caption2)
                        Text("Stays on your iPhone").font(.caption)
                    }
                    .opacity(0.75)
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 30, weight: .regular))
                    .frame(width: 62, height: 62)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Color.accentColor, Color.accentColor.mix(with: .black, by: 0.25)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: Color.accentColor.opacity(0.25), radius: 10, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("tool.scan")
    }

    // MARK: Tools

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tools").font(.headline)
                Spacer()
                Button("See All") { nav.tab = .tools }.font(.subheadline).accessibilityIdentifier("tool.all")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: 4), spacing: 14) {
                ImportPhotosButton(onPick: { d in Task { await model.importImages(d) } }) {
                    ToolTile(icon: "photo.on.rectangle", title: "Photos")
                }
                .accessibilityIdentifier("tool.photos")
                Button(action: importFiles) { ToolTile(icon: "folder", title: "Files") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.files")
                Button { Task { await model.startScan(.idCard) } } label: { ToolTile(icon: "person.text.rectangle", title: "ID Card") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.id")
                ImportPhotosButton(onPick: { d in ocrJob = OCRJob(images: d) }) {
                    ToolTile(icon: "text.viewfinder", title: "Text")
                }
                .accessibilityIdentifier("tool.text")
                Button { Task { await model.startScan(.scan, mode: .word) } } label: { ToolTile(icon: "doc.richtext", title: "To Word") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.word")
                Button { nav.picking = .sign } label: { ToolTile(icon: "signature", title: "Sign") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.sign")
                Button { nav.path.append(.idPhoto) } label: { ToolTile(icon: "person.crop.square", title: "ID Photo") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.idPhoto")
                Button { Task { await model.startScan(.scan, mode: .translate) } } label: { ToolTile(icon: "translate", title: "Translate") }
                    .buttonStyle(.plain).accessibilityIdentifier("tool.translate")
            }
            .padding(.vertical, 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    // MARK: Recents

    @ViewBuilder private var recents: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(!query.isEmpty ? "Results" : store.scans.isEmpty ? "Get Started" : "Recents").font(.headline)
                Spacer()
                if query.isEmpty && store.scans.count > shown.count {
                    Button("View All") { nav.tab = .files }.font(.subheadline).accessibilityIdentifier("viewAll")
                }
            }
            if shown.isEmpty {
                if query.isEmpty { gettingStarted } else { noResults }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                        ScanRow(scan: s, store: store, onText: { ocrScan = s })
                        if i == 0 && query.isEmpty { quickActions(s) }
                        if i < shown.count - 1 { Divider().padding(.leading, 74) }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    /// Instead of an empty page: three ways to begin, each one tap.
    private var gettingStarted: some View {
        VStack(spacing: 0) {
            startRow("camera", "Scan paper", "Hold the phone over a page and tap the button") {
                Task { await model.startScan(.scan) }
            }
            .accessibilityIdentifier("emptyScan")
            Divider().padding(.leading, 62)
            ImportPhotosButton(onPick: { d in Task { await model.importImages(d) } }) {
                StartRow(icon: "photo.on.rectangle", title: "Use a photo", detail: "Pick a picture of a document you already took")
            }
            Divider().padding(.leading, 62)
            startRow("folder", "Open a PDF", "Bring in files from the Files app", action: importFiles)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyState")
    }

    private func startRow(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { StartRow(icon: icon, title: title, detail: detail) }.buttonStyle(.plain)
    }

    private var noResults: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.tertiary)
            Text("No results").font(.headline)
            Text("Nothing matches “\(query)”. Search looks in titles and in the text of every page.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyState")
    }

    /// Share, To Word and Open for the newest scan, one tap away.
    private func quickActions(_ s: SavedScan) -> some View {
        HStack(spacing: 8) {
            ShareLink(item: store.sharePDF(s)) { quickLabel("Share", "square.and.arrow.up") }
                .buttonStyle(.plain).accessibilityIdentifier("quick.share")
            Button { nav.path.append(.convert(s, .word)) } label: { quickLabel("To Word", "doc.richtext") }
                .buttonStyle(.plain).accessibilityIdentifier("quick.word")
            Button { nav.path.append(.scan(s)) } label: { quickLabel("Open", "doc.text") }
                .buttonStyle(.plain).accessibilityIdentifier("quick.view")
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private func quickLabel(_ t: String, _ icon: String) -> some View {
        Label(t, systemImage: icon).font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }
}

struct StartRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Welcome

struct WelcomeSheet: View {
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Image(systemName: "doc.viewfinder").font(.system(size: 52, weight: .light)).foregroundStyle(Color.accentColor)
                Text("Welcome to Loupe").font(.largeTitle.weight(.bold))
            }
            .padding(.top, 40)
            VStack(alignment: .leading, spacing: 22) {
                point("camera", "Scan", "Hold the phone over a page and tap the round button. Loupe finds the edges and straightens it.")
                point("plus.rectangle.on.rectangle", "Many pages, one PDF", "After a page, tap Add Page. Save when you are done.")
                point("square.grid.2x2", "Tools", "Turn scans into Word or Excel, translate, sign, merge, lock, or make passport photos.")
                point("lock.shield", "Private", "Everything happens on this iPhone. No account, no upload, no internet needed.")
            }
            .padding(.horizontal, 28)
            Spacer()
            Button(action: onDone) {
                Text("Get Started").font(.headline).frame(maxWidth: .infinity).frame(height: 52)
                    .foregroundStyle(Color(.systemBackground))
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
        .interactiveDismissDisabled()
    }

    private func point(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Files

/// Every scan, by category or by name, with search.
struct FilesView: View {
    let store: ScanStore
    @State private var query = ""
    @State private var sort: Sort = .date
    @State private var category: ScanCategory?
    @State private var ocrScan: SavedScan?

    enum Sort: String, CaseIterable, Identifiable { case date = "Date", name = "Name", category = "Category"; var id: String { rawValue } }

    var list: [SavedScan] {
        var l = store.scans.filter { (category == nil || $0.category == category) && store.matches($0, query: query) }
        if sort == .name { l.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        return l
    }

    var body: some View {
        List {
            if sort == .category && query.isEmpty {
                ForEach(ScanCategory.allCases.filter { c in list.contains { $0.category == c } }) { c in
                    Section(c.rawValue) {
                        ForEach(list.filter { $0.category == c }) { s in row(s) }
                    }
                }
            } else if sort == .date && query.isEmpty {
                ForEach(Self.dateGroups(list), id: \.0) { title, items in
                    Section(title) { ForEach(items) { s in row(s) } }
                }
            } else {
                ForEach(list) { s in row(s) }
            }
        }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No scans yet" : "No results", systemImage: "folder",
                                       description: Text(query.isEmpty ? "Scans you save appear here." : "Nothing matches “\(query)”."))
            }
        }
        .navigationTitle("Files")
        .toolbarTitleDisplayMode(.inlineLarge)
        .contentMargins(.bottom, 90, for: .scrollContent)
        .searchable(text: $query, prompt: "Search titles and text")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort by", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Show", selection: $category) {
                        Text("All Categories").tag(ScanCategory?.none)
                        ForEach(ScanCategory.allCases) { c in Label(c.rawValue, systemImage: c.icon).tag(Optional(c)) }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityIdentifier("filesSort")
            }
        }
        .sheet(item: $ocrScan) { s in TextSheet(title: s.title) { await store.recognizeText(s) } }
    }

    /// Today, Yesterday, This Week, This Month, then month names.
    static func dateGroups(_ l: [SavedScan]) -> [(String, [SavedScan])] {
        let cal = Calendar.current, now = Date()
        func key(_ d: Date) -> String {
            if cal.isDateInToday(d) { return "Today" }
            if cal.isDateInYesterday(d) { return "Yesterday" }
            if cal.isDate(d, equalTo: now, toGranularity: .weekOfYear) { return "This Week" }
            if cal.isDate(d, equalTo: now, toGranularity: .month) { return "This Month" }
            return d.formatted(.dateTime.month(.wide).year())
        }
        var out: [(String, [SavedScan])] = []
        for s in l {
            let k = key(s.date)
            if let i = out.firstIndex(where: { $0.0 == k }) { out[i].1.append(s) } else { out.append((k, [s])) }
        }
        return out
    }

    private func row(_ s: SavedScan) -> some View {
        ScanRow(scan: s, store: store, onText: { ocrScan = s })
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .swipeActions {
                Button(role: .destructive) { store.delete(s) } label: { Label("Delete", systemImage: "trash") }
            }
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
                .frame(width: 52, height: 52)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
            Text(title).font(.caption).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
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
    @Environment(Nav.self) private var nav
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
                        if scan.kind == "word" || scan.kind == "excel" {
                            Label(scan.kind == "word" ? "Word" : "Excel", systemImage: scan.kind == "word" ? "doc.richtext.fill" : "tablecells.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(scan.kind == "word" ? Color.blue : Color.green)
                        } else {
                            Text(scan.category.rawValue).font(.caption2).foregroundStyle(.tertiary)
                        }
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
                Button { nav.path.append(.convert(scan, .word)) } label: { Label("To Word", systemImage: "doc.richtext") }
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
        .frame(width: 46, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(.separator), lineWidth: 0.5))
    }
}

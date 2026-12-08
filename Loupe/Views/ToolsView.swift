import SwiftUI
import ImageIO

// MARK: - Navigation

enum Route: Hashable {
    case scan(SavedScan)
    case tools
    case pages(SavedScan, PageMode)
    case merge
    case sign(SavedScan)
    case convert(SavedScan, ConvertTarget)
    case translate(SavedScan)
    case idPhoto
}

enum AppTab: Hashable { case home, files, tools }

enum PageMode: Hashable { case arrange, extract }

/// Tools that work on one saved scan (picked first when opened from the Tools list).
enum ScanTool: String, Identifiable {
    case arrange = "Reorder Pages", extract = "Extract Pages", sign = "Sign", lock = "Lock with Password",
         compress = "Compress", text = "Extract Text", word = "To Word", excel = "To Excel", translate = "Translate"
    var id: String { rawValue }
}

enum ToolSheet: Identifiable {
    case lock(SavedScan), compress(SavedScan), text(SavedScan)
    var id: String {
        switch self {
        case .lock(let s): return "lock\(s.id)"
        case .compress(let s): return "compress\(s.id)"
        case .text(let s): return "text\(s.id)"
        }
    }
}

@MainActor
@Observable
final class Nav {
    var tab: AppTab = .home
    var homePath: [Route] = []
    var filesPath: [Route] = []
    var toolsPath: [Route] = []
    /// The path of the tab on screen.
    var path: [Route] {
        get { tab == .home ? homePath : tab == .files ? filesPath : toolsPath }
        set { switch tab { case .home: homePath = newValue; case .files: filesPath = newValue; case .tools: toolsPath = newValue } }
    }
    var sheet: ToolSheet?
    var picking: ScanTool?

    func open(_ tool: ScanTool, on s: SavedScan) {
        switch tool {
        case .arrange: path.append(.pages(s, .arrange))
        case .extract: path.append(.pages(s, .extract))
        case .sign: path.append(.sign(s))
        case .lock: sheet = .lock(s)
        case .compress: sheet = .compress(s)
        case .text: sheet = .text(s)
        case .word: path.append(.convert(s, .word))
        case .excel: path.append(.convert(s, .excel))
        case .translate: path.append(.translate(s))
        }
    }
}

// MARK: - Tools list

struct ToolsView: View {
    @Bindable var model: ScanModel
    let store: ScanStore
    @Environment(Nav.self) private var nav
    var onImportFiles: () -> Void

    var body: some View {
        List {
            Section("Scan") {
                row("doc.viewfinder", "Scan", "Photograph pages; edges are found for you", "tools.scan") { Task { await model.startScan(.scan) } }
                row("person.text.rectangle", "ID Card", "Front and back on one A4 page, real size", "tools.id") { Task { await model.startScan(.idCard) } }
                row("person.crop.square", "ID Photo", "Passport and visa photos with a plain background", "tools.idPhoto") { nav.path.append(.idPhoto) }
            }
            Section("Import") {
                ImportPhotosButton(onPick: { d in Task { await model.importImages(d) } }) {
                    ToolRow(icon: "photo.on.rectangle", title: "Photos", detail: "Turn photos from your library into a scan")
                }
                .accessibilityIdentifier("tools.photos")
                row("folder", "Files", "Bring in PDFs and images from the Files app", "tools.files", action: onImportFiles)
            }
            Section("Convert") {
                row("text.viewfinder", "Extract Text", "Copy the text of a scan (Persian too)", "tools.text") { nav.picking = .text }
                row("doc.richtext", "To Word", "Photograph a page and edit it like a Word document", "tools.word") { Task { await model.startScan(.scan, mode: .word) } }
                row("tablecells", "To Excel", "Photograph a table and edit it like a spreadsheet", "tools.excel") { Task { await model.startScan(.scan, mode: .excel) } }
                row("translate", "Translate", "Photograph a page and translate it on this iPhone", "tools.translate") { Task { await model.startScan(.scan, mode: .translate) } }
            }
            Section("PDF Tools") {
                row("rectangle.stack.badge.plus", "Merge", "Join several scans into one PDF", "tools.merge") { nav.path.append(.merge) }
                row("doc.on.doc", "Extract Pages", "Copy some pages into a new PDF", "tools.extract") { nav.picking = .extract }
                row("arrow.up.arrow.down", "Reorder Pages", "Change the order or remove pages", "tools.arrange") { nav.picking = .arrange }
                row("signature", "Sign", "Draw your signature and place it on a page", "tools.sign") { nav.picking = .sign }
                row("lock", "Lock", "Share a copy that needs a password", "tools.lock") { nav.picking = .lock }
                row("arrow.down.right.and.arrow.up.left", "Compress", "Make the PDF smaller for email", "tools.compress") { nav.picking = .compress }
            }
        }
        .navigationTitle("Tools")
        .toolbarTitleDisplayMode(.inlineLarge)
        .contentMargins(.bottom, 90, for: .scrollContent)
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { ToolRow(icon: icon, title: title, detail: detail) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
    }
}

/// A tool in the Tools list: icon, name and what it does.
struct ToolRow: View {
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
                Text(title).font(.body).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

// MARK: - Pick a scan

struct ScanPicker: View {
    let tool: ScanTool
    let store: ScanStore
    let onPick: (SavedScan) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.scans.isEmpty {
                    ContentUnavailableView("No scans yet", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Scan or import a document first."))
                } else {
                    List(store.scans) { s in
                        Button {
                            dismiss()
                            onPick(s)
                        } label: {
                            HStack(spacing: 12) {
                                Thumb(url: store.thumbURL(s))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.title).foregroundStyle(.primary).lineLimit(1)
                                    Text("\(s.pageCount) page\(s.pageCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("pick.\(s.title)")
                    }
                }
            }
            .navigationTitle(tool.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("pickCancel") }
            }
        }
    }
}

// MARK: - Page thumbnails

/// Small page image, decoded at thumbnail size.
struct PageThumb: View {
    let url: URL
    var width: CGFloat = 44
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { Color(.tertiarySystemFill) }
        }
        .frame(width: width, height: width * 1.35)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(.separator), lineWidth: 0.5))
        .task(id: url) {
            let px = width * 3 * 1.35
            image = await Task.detached { PageThumb.load(url, maxPixel: px) }.value
        }
    }

    nonisolated static func load(_ url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }
}

// MARK: - Reorder / delete / extract pages

struct PageEditorView: View {
    let scan: SavedScan
    let mode: PageMode
    let store: ScanStore
    @Bindable var model: ScanModel
    @Environment(Nav.self) private var nav
    @State private var order: [Int] = []
    @State private var selected: Set<Int> = []
    @State private var working = false
    @State private var error: String?

    var urls: [URL] { store.pageURLs(scan) }

    var body: some View {
        List(selection: mode == .extract ? $selected : nil) {
            Section {
                ForEach(order, id: \.self) { i in
                    HStack(spacing: 14) {
                        PageThumb(url: urls[i])
                        Text("Page \(i + 1)")
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("pageRow.\(i + 1)")
                }
                .onMove(perform: mode == .arrange ? { order.move(fromOffsets: $0, toOffset: $1) } : nil)
                .onDelete(perform: mode == .arrange && order.count > 1 ? { order.remove(atOffsets: $0) } : nil)
            } footer: {
                Text(mode == .arrange ? "Drag ≡ to change the order. Tap ⊖ to remove a page."
                                      : "Select the pages to copy into a new document.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(mode == .arrange ? "Reorder Pages" : "Extract Pages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if mode == .arrange {
                    Button("Save") { Task { await saveOrder() } }
                        .disabled(working || order == Array(urls.indices))
                        .accessibilityIdentifier("savePages")
                } else {
                    Button("Extract \(selected.count)") { Task { await extract() } }
                        .disabled(working || selected.isEmpty)
                        .accessibilityIdentifier("extractPages")
                }
            }
        }
        .overlay { if working { ProgressView().controlSize(.large) } }
        .onAppear { if order.isEmpty { order = Array(urls.indices) } }
        .alert("Loupe", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func saveOrder() async {
        working = true
        defer { working = false }
        do {
            try await store.arrange(scan, order: order)
            model.toast = "Pages saved"
            nav.path.removeLast()
        } catch { self.error = error.localizedDescription }
    }

    private func extract() async {
        working = true
        defer { working = false }
        let pages = order.filter { selected.contains($0) }
        let label = pages.count == 1 ? "page \(pages[0] + 1)" : "\(pages.count) pages"
        do {
            let new = try await store.extract(scan, pages: pages, title: "\(scan.title) (\(label))")
            model.toast = "New document · \(pages.count) page\(pages.count == 1 ? "" : "s")"
            nav.path = [.scan(new)]
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Merge

struct MergeView: View {
    let store: ScanStore
    @Bindable var model: ScanModel
    @Environment(Nav.self) private var nav
    @State private var chosen: [SavedScan] = []
    @State private var title = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        List {
            Section("Name") {
                TextField("Merged document", text: $title).accessibilityIdentifier("mergeTitle")
            }
            Section {
                ForEach(store.scans) { s in
                    Button {
                        if let i = chosen.firstIndex(of: s) { chosen.remove(at: i) } else { chosen.append(s) }
                    } label: {
                        HStack(spacing: 12) {
                            Thumb(url: store.thumbURL(s))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).foregroundStyle(.primary).lineLimit(1)
                                Text("\(s.pageCount) page\(s.pageCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let i = chosen.firstIndex(of: s) {
                                Text("\(i + 1)").font(.footnote.weight(.bold)).foregroundStyle(.white)
                                    .frame(width: 26, height: 26).background(Circle().fill(Color.accentColor))
                            } else {
                                Circle().stroke(Color(.tertiaryLabel), lineWidth: 1.5).frame(width: 26, height: 26)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("merge.\(s.title)")
                }
            } header: {
                Text("Documents")
            } footer: {
                Text("Tap documents in the order they should appear.")
            }
        }
        .navigationTitle("Merge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Merge") { Task { await merge() } }
                    .disabled(chosen.count < 2 || working)
                    .accessibilityIdentifier("mergeConfirm")
            }
        }
        .overlay { if working { ProgressView().controlSize(.large) } }
        .alert("Loupe", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func merge() async {
        working = true
        defer { working = false }
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty ? "Merged \(model.defaultTitle().suffix(16))" : title
        do {
            let new = try await store.merge(chosen, title: name)
            model.toast = "Merged · \(new.pageCount) pages"
            nav.path = [.scan(new)]
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Lock

struct LockSheet: View {
    let scan: SavedScan
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var again = ""
    @State private var result: URL?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Section {
                        Label("Protected with a password", systemImage: "lock.fill")
                            .accessibilityIdentifier("lockedOK")
                        ShareLink(item: result) { Label("Share Locked PDF", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("shareLocked")
                    } footer: {
                        Text("The password is needed to open the file. Your copy in Loupe stays unlocked.")
                    }
                } else {
                    Section {
                        SecureField("Password", text: $password).accessibilityIdentifier("lockPassword")
                        SecureField("Repeat password", text: $again).accessibilityIdentifier("lockAgain")
                    } footer: {
                        Text(password.isEmpty || password == again ? "Loupe cannot recover a forgotten password."
                                                                    : "The passwords do not match.")
                    }
                }
            }
            .navigationTitle("Lock PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("lockDone") }
                if result == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Lock") {
                            working = true
                            let s = scan, pw = password
                            Task {
                                result = await Task.detached { ScanStore.exportLocked(s, password: pw) }.value
                                working = false
                            }
                        }
                        .disabled(password.count < 4 || password != again || working)
                        .accessibilityIdentifier("lockConfirm")
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Compress

struct CompressSheet: View {
    let scan: SavedScan
    @Environment(\.dismiss) private var dismiss
    @State private var files: [ScanStore.Compression: URL] = [:]
    @State private var choice: ScanStore.Compression = .medium

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(ScanStore.Compression.allCases) { c in
                        Button { choice = c } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.rawValue).foregroundStyle(.primary)
                                    Text(c == .small ? "Good for email" : c == .medium ? "Balanced" : "Best quality")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let u = files[c] {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(ScanStore.fileSize(u)), countStyle: .file))
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("size.\(c.rawValue)")
                                } else {
                                    ProgressView()
                                }
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(choice == c ? 1 : 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("compress.\(c.rawValue)")
                    }
                }
                Section {
                    if let u = files[choice] {
                        ShareLink(item: u) { Label("Share \(choice.rawValue) PDF", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("shareCompressed")
                    }
                }
            }
            .navigationTitle("Compress")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("compressDone") }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            let s = scan
            for c in ScanStore.Compression.allCases {
                if let u = await Task.detached(operation: { ScanStore.exportCompressed(s, c) }).value { files[c] = u }
            }
        }
    }
}

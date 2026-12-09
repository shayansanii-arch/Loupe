import SwiftUI

/// A saved scan: its pages, share as PDF or images, extract text, rename, delete.
struct ViewerView: View {
    let scan: SavedScan
    let store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @Environment(Nav.self) private var nav
    @State private var page = 0
    @State private var showText = false
    @State private var confirmDelete = false
    @State private var renaming = false
    @State private var newTitle = ""

    var current: SavedScan { store.scans.first { $0.id == scan.id } ?? scan }

    var body: some View {
        let urls = store.pageURLs(current)
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(Array(urls.enumerated()), id: \.offset) { i, url in
                    ZoomableImage(url: url).tag(i)
                        .id("\(url.path)-\(Self.stamp(url))")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            Text("Page \(page + 1) of \(urls.count)")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.vertical, 8)
                .accessibilityIdentifier("viewerPageIndicator")
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(current.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newTitle = current.title; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                    Picker(selection: Binding(get: { current.category },
                                              set: { store.update(current, title: current.title, category: $0) })) {
                        ForEach(ScanCategory.allCases) { c in Label(c.rawValue, systemImage: c.icon).tag(c) }
                    } label: { Label("Category", systemImage: "folder") }
                    .pickerStyle(.menu)
                    ShareLink(items: urls) { Label("Share Images", systemImage: "photo.on.rectangle") }
                    Section("Convert") {
                        ForEach([ScanTool.word, .excel, .translate]) { t in
                            Button { nav.open(t, on: current) } label: { Label(t.rawValue, systemImage: Self.icon(t)) }
                        }
                    }
                    Section("PDF Tools") {
                        ForEach([ScanTool.arrange, .extract, .sign, .lock, .compress]) { t in
                            Button { nav.open(t, on: current) } label: { Label(t.rawValue, systemImage: Self.icon(t)) }
                        }
                    }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("viewerMore")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 0) {
                ShareLink(item: store.sharePDF(current)) { ActionLabel(icon: "square.and.arrow.up", title: "Share") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sharePDF")
                Button { showText = true } label: { ActionLabel(icon: "text.viewfinder", title: "Text") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("extractText")
                Button { nav.open(.word, on: current) } label: { ActionLabel(icon: "doc.richtext", title: "To Word") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("viewerWord")
                Button { nav.open(.sign, on: current) } label: { ActionLabel(icon: "signature", title: "Sign") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("viewerSign")
                Button { confirmDelete = true } label: { ActionLabel(icon: "trash", title: "Delete", tint: .red) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("deleteScan")
            }
            .padding(.horizontal, 8).padding(.top, 6)
            .background(.bar)
        }
        .sheet(isPresented: $showText) {
            TextSheet(title: current.title) { await store.recognizeText(current) }
        }
        .confirmationDialog("Delete “\(current.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Scan", role: .destructive) {
                store.delete(current)
                dismiss()
            }
            .accessibilityIdentifier("confirmDeleteScan")
        } message: { Text("The PDF and images are removed from this iPhone.") }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { store.update(current, title: newTitle, category: current.category) }
        }
    }
}

extension ViewerView {
    static func stamp(_ url: URL) -> Double {
        ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
            .timeIntervalSince1970
    }

    static func icon(_ t: ScanTool) -> String {
        switch t {
        case .arrange: return "arrow.up.arrow.down"
        case .extract: return "doc.on.doc"
        case .sign: return "signature"
        case .lock: return "lock"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .text: return "text.viewfinder"
        case .word: return "doc.richtext"
        case .excel: return "tablecells"
        case .translate: return "translate"
        }
    }
}

/// Icon with a caption underneath; the whole area is tappable.
struct ActionLabel: View {
    let icon: String
    let title: String
    var tint: Color = .primary
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 19)).frame(height: 22)
            Text(title).font(.caption2)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// Pinch to zoom, double-tap to zoom in or reset.
struct ZoomableImage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(MagnifyGesture()
                        .onChanged { scale = max(1, min(6, base * $0.magnification)) }
                        .onEnded { _ in base = scale; if scale == 1 { offset = .zero; baseOffset = .zero } })
                    .simultaneousGesture(scale > 1 ? DragGesture()
                        .onChanged { offset = CGSize(width: baseOffset.width + $0.translation.width, height: baseOffset.height + $0.translation.height) }
                        .onEnded { _ in baseOffset = offset } : nil)
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(duration: 0.3)) {
                            if scale > 1 { scale = 1; offset = .zero; baseOffset = .zero } else { scale = 2.5 }
                            base = scale
                        }
                    }
                    .accessibilityIdentifier("viewerPage")
            } else {
                ProgressView()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task {
            let path = url.path
            image = await Task.detached { UIImage(contentsOfFile: path)?.preparingForDisplay() }.value
        }
    }
}

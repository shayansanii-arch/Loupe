import SwiftUI
import UIKit

// MARK: - Shared bits

/// The system share sheet for a file made on demand.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ShareFile: Identifiable { let id = UUID(); let url: URL }

/// Font size, bold, alignment and "edit text", like the bar above the keyboard in Word.
struct FormatBar: View {
    var bold: Bool
    var align: LItem.Align?
    let onBigger: () -> Void
    let onSmaller: () -> Void
    let onBold: () -> Void
    let onAlign: (() -> Void)?
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            key("textformat.size.larger", "Larger", "fmtBigger", action: onBigger)
            key("textformat.size.smaller", "Smaller", "fmtSmaller", action: onSmaller)
            key("bold", "Bold", "fmtBold", on: bold, action: onBold)
            if let onAlign {
                key(align == .center ? "text.aligncenter" : align == .right ? "text.alignright" : "text.alignleft",
                    "Alignment", "fmtAlign", action: onAlign)
            }
            Divider().frame(height: 24).padding(.horizontal, 4)
            key("character.cursor.ibeam", "Edit Text", "fmtEdit", action: onEdit)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func key(_ icon: String, _ label: String, _ id: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(on ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Text editing in a sheet: one field per piece of the line (pieces are the columns of a row).
struct EditTextSheet: View {
    let title: String
    @State var pieces: [String]
    let onSave: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Int?

    var body: some View {
        NavigationStack {
            Form {
                ForEach(pieces.indices, id: \.self) { i in
                    Section(pieces.count > 1 ? "Column \(i + 1)" : "") {
                        TextField("Text", text: $pieces[i], axis: .vertical)
                            .lineLimit(1...12)
                            .focused($focus, equals: i)
                            .accessibilityIdentifier("editField\(i)")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onSave(pieces); dismiss() }.accessibilityIdentifier("editDone")
                }
            }
            .onAppear { focus = 0 }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Keeps earlier versions for Undo / Redo.
struct History<T> {
    private(set) var past: [T] = []
    private(set) var future: [T] = []
    mutating func push(_ old: T) { past.append(old); if past.count > 60 { past.removeFirst() }; future.removeAll() }
    mutating func undo(_ current: T) -> T? { guard let p = past.popLast() else { return nil }; future.append(current); return p }
    mutating func redo(_ current: T) -> T? { guard let f = future.popLast() else { return nil }; past.append(current); return f }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
}

// MARK: - Word

/// The scan as an editable Word-like document: pages look like the paper, text can be changed,
/// made bigger or bold, and the result exported as .docx.
struct WordEditorView: View {
    let scan: SavedScan
    let store: ScanStore
    @State private var doc: LDoc?
    @State private var history = History<LDoc>()
    @State private var selection: Sel?
    @State private var editing: Sel?
    @State private var share: ShareFile?
    @State private var saving = false
    @State private var savedTitle: String?
    /// The Word file this editor saves to, once saved.
    @State private var file: SavedScan?

    struct Sel: Hashable, Identifiable {
        var page: Int
        var item: UUID
        var cell: Int? = nil
        var id: String { "\(page)-\(item)-\(cell ?? -1)" }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                if let doc {
                    if doc.isEmpty {
                        ContentUnavailableView("No text found", systemImage: "text.viewfinder",
                                               description: Text("Try a sharper photo with good light."))
                            .padding(.top, 80)
                    }
                    LazyVStack(spacing: 16) {
                        ForEach(doc.pages.indices, id: \.self) { pi in
                            let page = doc.pages[pi]
                            if !page.items.isEmpty {
                                PaperPage(page: page, pageIndex: pi, scale: (geo.size.width - 24) / page.width,
                                          selection: $selection)
                            }
                        }
                    }
                    .padding(12)
                    .padding(.bottom, 80)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("wordPreview")
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Reading the page layout…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 140)
                }
            }
            .background(Color(.systemGray5))
            .onTapGesture { selection = nil }
        }
        .safeAreaInset(edge: .bottom) {
            if let sel = selection, let st = style(sel) {
                FormatBar(bold: st.bold, align: sel.cell == nil ? st.align : nil,
                          onBigger: { change(sel, size: { $0 + 1 }, bold: nil) },
                          onSmaller: { change(sel, size: { max(5, $0 - 1) }, bold: nil) },
                          onBold: { change(sel, size: nil, bold: !st.bold) },
                          onAlign: sel.cell == nil ? { cycleAlign(sel) } : nil,
                          onEdit: { editing = sel })
            } else if doc != nil {
                Text("Tap text to change it").font(.footnote).foregroundStyle(.secondary)
                    .padding(.vertical, 10).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .navigationTitle("Word")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!history.canUndo).accessibilityLabel("Undo").accessibilityIdentifier("undo")
                Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!history.canRedo).accessibilityLabel("Redo")
                Button { export() } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(doc == nil).accessibilityLabel("Export .docx").accessibilityIdentifier("exportOffice")
            }
        }
        .safeAreaInset(edge: .top) {
            SaveBar(kind: "Word", isFile: (file ?? scan).kind == "word", saving: saving, savedTitle: savedTitle) { save() }
                .disabled(doc == nil || doc?.isEmpty == true)
        }
        .sheet(item: $editing) { sel in
            EditTextSheet(title: sel.cell == nil ? "Edit Text" : "Edit Cell", pieces: pieces(sel)) { setPieces(sel, $0) }
        }
        .sheet(item: $share) { f in ShareSheet(items: [f.url]).ignoresSafeArea() }
        .task {
            if doc == nil { doc = await store.layout(scan) }
        }
    }

    // MARK: Editing

    private func index(_ s: Sel) -> Int? { doc?.pages[s.page].items.firstIndex { $0.id == s.item } }

    private func style(_ s: Sel) -> (bold: Bool, align: LItem.Align)? {
        guard let doc, let i = index(s) else { return nil }
        let it = doc.pages[s.page].items[i]
        if let c = s.cell, let t = it.table, c < t.cells.count { return (t.cells[c].bold, .left) }
        return (it.bold, it.align)
    }

    private func mutate(_ f: (inout LDoc) -> Void) {
        guard var d = doc else { return }
        history.push(d)
        f(&d)
        doc = d
        let s = file ?? scan
        Task.detached { ScanStore.saveLayout(s, d) }
    }

    private func change(_ s: Sel, size: ((Double) -> Double)?, bold: Bool?) {
        guard let i = index(s) else { return }
        mutate { d in
            if let c = s.cell {
                if let size { let old = d.pages[s.page].items[i].table?.cells[c].size ?? 11; d.pages[s.page].items[i].table?.cells[c].size = size(old) }
                if let bold { d.pages[s.page].items[i].table?.cells[c].bold = bold }
            } else {
                if let size { let old = d.pages[s.page].items[i].size; d.pages[s.page].items[i].size = size(old) }
                if let bold { d.pages[s.page].items[i].bold = bold }
            }
        }
    }

    private func cycleAlign(_ s: Sel) {
        guard let i = index(s) else { return }
        mutate { d in
            let a = d.pages[s.page].items[i].align
            d.pages[s.page].items[i].align = a == .left ? .center : a == .center ? .right : .left
        }
    }

    private func pieces(_ s: Sel) -> [String] {
        guard let doc, let i = index(s) else { return [""] }
        let it = doc.pages[s.page].items[i]
        if let c = s.cell { return [it.table?.cells[c].text ?? ""] }
        return it.segments.map(\.text)
    }

    private func setPieces(_ s: Sel, _ p: [String]) {
        guard let i = index(s) else { return }
        mutate { d in
            if let c = s.cell { d.pages[s.page].items[i].table?.cells[c].text = p.first ?? "" }
            else { for (k, t) in p.enumerated() where k < d.pages[s.page].items[i].segments.count { d.pages[s.page].items[i].segments[k].text = t } }
        }
    }

    private func undo() { if let d = doc, let p = history.undo(d) { doc = p; let s = file ?? scan; Task.detached { ScanStore.saveLayout(s, p) } } }
    private func redo() { if let d = doc, let n = history.redo(d) { doc = n; let s = file ?? scan; Task.detached { ScanStore.saveLayout(s, n) } } }

    /// Saves the edited document as a Word file in the library (a new file the first time, then in place).
    private func save() {
        guard let doc, !saving else { return }
        saving = true
        let pages = doc.pages.filter { !$0.items.isEmpty }.compactMap { p -> (CGImage, CGSize)? in
            let r = ImageRenderer(content: PaperPage(page: p, pageIndex: 0, scale: 2, selection: .constant(nil)))
            r.scale = 1
            return r.cgImage.map { ($0, CGSize(width: p.width, height: p.height)) }
        }
        let text = doc.pages.flatMap(\.items).map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        Task {
            if let s = await OfficeFile.save(from: file ?? scan, kind: "word", pages: pages, text: text, store: store,
                                              extra: { ScanStore.saveLayout($0, doc) }) {
                savedTitle = s.title
                file = s
            }
            saving = false
        }
    }

    private func export() {
        guard let doc else { return }
        let s = scan
        Task {
            let url = await Task.detached { ScanStore.exportFile(DocxLayoutWriter.make(doc, title: s.title), name: s.title, ext: "docx") }.value
            if let url { share = ShareFile(url: url) }
        }
    }
}

/// One page drawn like paper: text flows down the page with the scan's spacing; pictures sit where they were.
struct PaperPage: View {
    let page: LPage
    let pageIndex: Int
    let scale: Double
    @Binding var selection: WordEditorView.Sel?

    var body: some View {
        let k = scale
        let width = (page.right - page.left) * k
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(flow.enumerated()), id: \.element.id) { n, it in
                    let prevBottom = n == 0 ? (page.items.first?.top ?? 0) : (flow[n - 1].kind == .rule ? flow[n - 1].top : flow[n - 1].bottom)
                    itemView(it, width: width)
                        .padding(.top, max(0, it.top - prevBottom) * k)
                }
            }
            .frame(width: width, alignment: .topLeading)
            .padding(.leading, page.left * k)
            .padding(.top, (page.items.first?.top ?? 0) * k)
            ForEach(page.items.filter { $0.kind == .image }) { it in
                if let d = it.image, let ui = UIImage(data: d) {
                    Image(uiImage: ui).resizable()
                        .frame(width: (it.x1 - it.x0) * k, height: (it.bottom - it.top) * k)
                        .offset(x: it.x0 * k, y: it.top * k)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: page.width * k, alignment: .topLeading)
        .frame(minHeight: page.height * k, alignment: .topLeading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
    }

    private var flow: [LItem] { page.items.filter { $0.kind != .image } }

    private func font(_ size: Double, bold: Bool) -> Font {
        .system(size: max(3, size * scale), weight: bold ? .bold : .regular)
    }

    @ViewBuilder private func itemView(_ it: LItem, width: Double) -> some View {
        let k = scale
        let selected = selection?.item == it.id && selection?.cell == nil
        switch it.kind {
        case .text, .list:
            let indent = max(0, it.x0 - page.left) * k
            Group {
                if it.segments.count == 1 {
                    let t = (it.kind == .list ? "•  " : "") + (it.segments.first?.text ?? "")
                    let rtl = isRightToLeft(t)
                    Text(t)
                        .font(font(it.size, bold: it.bold))
                        .multilineTextAlignment(it.align == .center ? .center : (it.align == .right || rtl) ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: it.align == .center ? .center : (it.align == .right || rtl) ? .trailing : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, it.align == .left ? indent : 0)
                } else {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(it.segments.enumerated()), id: \.offset) { i, s in
                            if s.rightAligned {
                                Text(s.text).font(font(it.size, bold: false)).lineLimit(1)
                                    .frame(width: max(1, (s.x - page.left) * k), alignment: .trailing)
                            } else {
                                Text(s.text).font(font(it.size, bold: it.bold && i == 0)).lineLimit(i == 0 ? nil : 1)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: max(1, width - (s.x - page.left) * k), alignment: .leading)
                                    .offset(x: i == 0 ? indent : (s.x - page.left) * k)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .foregroundStyle(.black)
            .padding(.bottom, it.ruleBelow ? 2 * k : 0)
            .overlay(alignment: .bottom) { if it.ruleBelow { Rectangle().fill(.black).frame(height: max(0.5, 0.75 * k)) } }
            .background(selected ? Color.accentColor.opacity(0.12) : .clear)
            .overlay(Rectangle().stroke(selected ? Color.accentColor : .clear, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { selection = .init(page: pageIndex, item: it.id) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("docText")
        case .rule:
            Rectangle().fill(.black).frame(width: (it.x1 - it.x0) * k, height: max(0.5, 0.75 * k))
                .padding(.leading, max(0, it.x0 - page.left) * k)
        case .table:
            if let t = it.table {
                TableCanvas(table: t, scale: k, selectedCell: selection?.item == it.id ? selection?.cell : nil) { c in
                    selection = .init(page: pageIndex, item: it.id, cell: c)
                }
                .padding(.leading, max(0, t.colX[0] - page.left) * k)
            }
        case .image:
            EmptyView()
        }
    }
}

/// A table drawn from its column and row lines; merged cells span several.
struct TableCanvas: View {
    let table: LTable
    let scale: Double
    var selectedCell: Int?
    var onTap: (Int) -> Void

    var body: some View {
        let k = scale
        let x0 = table.colX[0], y0 = table.rowY[0]
        ZStack(alignment: .topLeading) {
            Rectangle().stroke(.black, lineWidth: 0.75)
                .frame(width: (table.colX.last! - x0) * k, height: (table.rowY.last! - y0) * k)
            ForEach(Array(table.cells.enumerated()), id: \.offset) { i, c in
                let cx = table.colX[c.c] - x0, cy = table.rowY[c.r] - y0
                let w = table.colX[min(table.cols, c.c + c.cs)] - table.colX[c.c]
                let h = table.rowY[min(table.rows, c.r + c.rs)] - table.rowY[c.r]
                Text(c.text)
                    .font(.system(size: max(3, c.size * k), weight: c.bold ? .bold : .regular))
                    .foregroundStyle(.black)
                    .minimumScaleFactor(0.5)
                    .padding(3 * k)
                    .frame(width: w * k, height: h * k, alignment: isRightToLeft(c.text) || c.right == true ? .topTrailing : .topLeading)
                    .overlay(Rectangle().stroke(.black, lineWidth: 0.5))
                    .overlay(Rectangle().stroke(selectedCell == i ? Color.accentColor : .clear, lineWidth: 2))
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(i) }
                    .offset(x: cx * k, y: cy * k)
            }
        }
        .frame(width: (table.colX.last! - x0) * k, height: (table.rowY.last! - y0) * k, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tablePreview")
    }
}

// MARK: - Excel

/// The scan as an editable spreadsheet: columns A, B, C…, row numbers, merged cells kept; exports .xlsx and .csv.
struct ExcelEditorView: View {
    let scan: SavedScan
    let store: ScanStore
    @State private var sheets: [LSheet]?
    @State private var current = 0
    @State private var history = History<[LSheet]>()
    @State private var selected: Int?          // index into the sheet's cells
    @State private var editing: EditCell?
    @State private var share: ShareFile?
    @State private var zoom: Double = 1
    @State private var saving = false
    @State private var savedTitle: String?
    @State private var file: SavedScan?

    struct EditCell: Identifiable { let id = UUID(); let cell: Int }

    var body: some View {
        VStack(spacing: 0) {
            if let sheets {
                if sheets.isEmpty || sheets[current].table.cells.isEmpty {
                    ContentUnavailableView("No table or text found", systemImage: "tablecells")
                } else {
                    Text(sheets.contains { $0.bordered } ? "\(sheets.filter(\.bordered).count) table\(sheets.filter(\.bordered).count == 1 ? "" : "s") found · tap a cell to change it" : "No table lines found: the text is laid out in rows · tap a cell to change it")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier(sheets.contains { $0.bordered } ? "tablesFound" : "noTables")
                    ScrollView([.horizontal, .vertical]) {
                        SheetGrid(sheet: sheets[current], scale: zoom, selected: $selected)
                            .padding(8)
                    }
                    .background(Color(.systemGray6))
                    if sheets.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(sheets.indices, id: \.self) { i in
                                    Button(sheets[i].name) { current = i; selected = nil }
                                        .font(.subheadline.weight(i == current ? .semibold : .regular))
                                        .padding(.horizontal, 12).frame(height: 34)
                                        .background(i == current ? Color(.secondarySystemGroupedBackground) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        .background(.bar)
                    }
                }
            } else {
                Spacer()
                ProgressView("Finding tables…")
                Spacer()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let i = selected, let sheets, i < sheets[current].table.cells.count {
                let c = sheets[current].table.cells[i]
                FormatBar(bold: c.bold, align: c.right == true ? .right : .left,
                          onBigger: { mutate(i) { $0.size += 1 } },
                          onSmaller: { mutate(i) { $0.size = max(5, $0.size - 1) } },
                          onBold: { mutate(i) { $0.bold.toggle() } },
                          onAlign: { mutate(i) { $0.right = !($0.right ?? false) } },
                          onEdit: { editing = EditCell(cell: i) })
            }
        }
        .navigationTitle("Excel")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!history.canUndo).accessibilityLabel("Undo")
                Menu {
                    Button { zoom = min(2, zoom + 0.25) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    Button { zoom = max(0.5, zoom - 0.25) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                } label: { Image(systemName: "magnifyingglass") }
                Menu {
                    Button { export(csv: false) } label: { Label("Excel (.xlsx)", systemImage: "tablecells") }
                    Button { export(csv: true) } label: { Label("CSV", systemImage: "doc.plaintext") }
                } label: { Image(systemName: "square.and.arrow.up") }
                .disabled(sheets == nil)
                .accessibilityLabel("Export")
                .accessibilityIdentifier("exportOffice")
            }
        }
        .safeAreaInset(edge: .top) {
            SaveBar(kind: "Excel", isFile: (file ?? scan).kind == "excel", saving: saving, savedTitle: savedTitle) { save() }
                .disabled(sheets?.isEmpty ?? true)
        }
        .sheet(item: $editing) { e in
            EditTextSheet(title: "Edit Cell", pieces: [sheets?[current].table.cells[e.cell].text ?? ""]) { p in
                mutate(e.cell) { $0.text = p.first ?? "" }
            }
        }
        .sheet(item: $share) { f in ShareSheet(items: [f.url]).ignoresSafeArea() }
        .task {
            if sheets == nil {
                let s = await store.sheets(scan)
                sheets = s
                if let i = s.firstIndex(where: \.bordered) { current = i }
            }
        }
    }

    private func mutate(_ i: Int, _ f: (inout LCell) -> Void) {
        guard var s = sheets else { return }
        history.push(s)
        f(&s[current].table.cells[i])
        sheets = s
        let scan = file ?? scan
        Task.detached { ScanStore.saveSheets(scan, s) }
    }

    private func save() {
        guard let sheets, !saving else { return }
        saving = true
        let pages = sheets.compactMap { sh -> (CGImage, CGSize)? in
            let r = ImageRenderer(content: SheetGrid(sheet: sh, scale: 1, selected: .constant(nil)).padding(16).background(Color.white))
            r.scale = 2
            guard let img = r.cgImage else { return nil }
            return (img, CGSize(width: Double(img.width) / 2, height: Double(img.height) / 2))
        }
        let text = sheets.flatMap { $0.table.cells.map(\.text) }.filter { !$0.isEmpty }.joined(separator: "\n")
        Task {
            if let s = await OfficeFile.save(from: file ?? scan, kind: "excel", pages: pages, text: text, store: store,
                                              extra: { ScanStore.saveSheets($0, sheets) }) {
                savedTitle = s.title
                file = s
            }
            saving = false
        }
    }

    private func undo() {
        if let s = sheets, let p = history.undo(s) { sheets = p; let scan = file ?? scan; Task.detached { ScanStore.saveSheets(scan, p) } }
    }

    private func export(csv: Bool) {
        guard let sheets else { return }
        let s = scan, cur = sheets[current]
        Task {
            let url = await Task.detached { () -> URL? in
                if csv { return ScanStore.exportFile(Data(XlsxWriter.csv(cur.table.grid).utf8), name: s.title, ext: "csv") }
                return ScanStore.exportFile(XlsxLayoutWriter.make(sheets), name: s.title, ext: "xlsx")
            }.value
            if let url { share = ShareFile(url: url) }
        }
    }
}

/// Spreadsheet look: header row (A, B…), row numbers, white cells with grid lines.
struct SheetGrid: View {
    let sheet: LSheet
    let scale: Double
    @Binding var selected: Int?

    var body: some View {
        let t = sheet.table
        let k = scale
        let hw = 30.0, hh = 22.0
        let x0 = t.colX[0], y0 = t.rowY[0]
        let W = (t.colX.last! - x0) * k, H = (t.rowY.last! - y0) * k
        ZStack(alignment: .topLeading) {
            // Headers
            ForEach(0..<t.cols, id: \.self) { c in
                Text(XlsxWriter.column(c)).font(.caption2).foregroundStyle(.secondary)
                    .frame(width: (t.colX[c + 1] - t.colX[c]) * k, height: hh)
                    .background(Color(.systemGray5))
                    .overlay(Rectangle().stroke(Color(.systemGray3), lineWidth: 0.5))
                    .offset(x: hw + (t.colX[c] - x0) * k)
            }
            ForEach(0..<t.rows, id: \.self) { r in
                Text("\(r + 1)").font(.caption2).foregroundStyle(.secondary)
                    .frame(width: hw, height: (t.rowY[r + 1] - t.rowY[r]) * k)
                    .background(Color(.systemGray5))
                    .overlay(Rectangle().stroke(Color(.systemGray3), lineWidth: 0.5))
                    .offset(y: hh + (t.rowY[r] - y0) * k)
            }
            Color(.systemGray5).frame(width: hw, height: hh)
            // Sheet
            ZStack(alignment: .topLeading) {
                Color.white
                // Light grid where there are no cells.
                Path { p in
                    for x in t.colX { p.move(to: CGPoint(x: (x - x0) * k, y: 0)); p.addLine(to: CGPoint(x: (x - x0) * k, y: H)) }
                    for y in t.rowY { p.move(to: CGPoint(x: 0, y: (y - y0) * k)); p.addLine(to: CGPoint(x: W, y: (y - y0) * k)) }
                }
                .stroke(Color(.systemGray4), lineWidth: 0.5)
                ForEach(Array(t.cells.enumerated()), id: \.offset) { i, c in
                    let w = t.colX[min(t.cols, c.c + c.cs)] - t.colX[c.c]
                    let h = t.rowY[min(t.rows, c.r + c.rs)] - t.rowY[c.r]
                    Text(c.text)
                        .font(.system(size: max(4, c.size * k), weight: c.bold ? .bold : .regular))
                        .foregroundStyle(.black)
                        .minimumScaleFactor(0.5)
                        .padding(3 * k)
                        .frame(width: w * k, height: h * k, alignment: c.right == true || isRightToLeft(c.text) ? .topTrailing : .topLeading)
                        .background(Color.white)
                        .overlay(Rectangle().stroke(sheet.bordered ? Color.black : Color(.systemGray4), lineWidth: sheet.bordered ? 0.75 : 0.5))
                        .overlay(Rectangle().stroke(selected == i ? Color.green : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                        .onTapGesture { selected = i }
                        .offset(x: (t.colX[c.c] - x0) * k, y: (t.rowY[c.r] - y0) * k)
                        .accessibilityIdentifier("cell.\(XlsxWriter.column(c.c))\(c.r + 1)")
                }
                ForEach(Array(sheet.pictures.enumerated()), id: \.offset) { _, p in
                    if let ui = UIImage(data: p.data) {
                        Image(uiImage: ui).resizable()
                            .frame(width: p.frame.width * k, height: p.frame.height * k)
                            .offset(x: p.frame.minX * k, y: p.frame.minY * k)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: W, height: H, alignment: .topLeading)
            .environment(\.colorScheme, .light)
            .offset(x: hw, y: hh)
        }
        .frame(width: hw + W, height: hh + H, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tablePreview")
    }
}


// MARK: - Saving as a file

/// "Save" strip at the top of the Word and Excel editors.
struct SaveBar: View {
    let kind: String
    let isFile: Bool
    let saving: Bool
    let savedTitle: String?
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let savedTitle {
                Label("Saved to Files as “\(savedTitle)”", systemImage: "checkmark.circle.fill")
                    .font(.footnote).foregroundStyle(.green).lineLimit(1)
                    .accessibilityIdentifier("officeSaved")
            } else {
                Text(isFile ? "Changes are kept. Save to update the file." : "Save it as a \(kind) file in your library.")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button(action: onSave) {
                if saving { ProgressView() } else { Text("Save").fontWeight(.semibold) }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .frame(minHeight: 44)
            .accessibilityIdentifier("saveOffice")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.bar)
    }
}

enum OfficeFile {
    /// Writes the edited pages as a library item of the given kind. From a scan: a new item;
    /// from a Word or Excel file: the same item, updated.
    @MainActor
    static func save(from scan: SavedScan, kind: String, pages: [(CGImage, CGSize)], text: String,
                     store: ScanStore, extra: @escaping @Sendable (SavedScan) -> Void) async -> SavedScan? {
        guard let first = pages.first?.0 else { return nil }
        var m = scan
        if scan.kind != kind {
            m.id = UUID()
            m.title = scan.title + (kind == "word" ? " (Word)" : " (Excel)")
            m.kind = kind
        }
        m.date = Date()
        m.dpi = 144
        m.widthPx = first.width; m.heightPx = first.height
        m.pageCount = pages.count
        let meta = m
        let images = pages.map(\.0)
        let inches = pages.map { CGSize(width: $0.1.width / 72, height: $0.1.height / 72) as CGSize? }
        let ok = await Task.detached { () -> Bool in
            do {
                try ScanStore.write(pages: images, meta: meta, pageInches: inches)
                extra(meta)
                try? text.write(to: ScanStore.folder(meta).appendingPathComponent("text.txt"), atomically: true, encoding: .utf8)
                return true
            } catch { return false }
        }.value
        guard ok else { return nil }
        store.reload()
        return store.scans.first { $0.id == meta.id } ?? meta
    }
}

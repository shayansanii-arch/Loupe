import SwiftUI
import UIKit
import PDFKit
import ImageIO
import CoreText
import UniformTypeIdentifiers
import Observation

struct SavedScan: Codable, Identifiable, Hashable {
    var id: UUID
    var title: String
    var category: ScanCategory
    var date: Date
    var kind: String
    var paper: String
    var dpi: Int
    var widthPx: Int
    var heightPx: Int
    var pageCount: Int
    /// PDF page sizes in points (nil in scans saved before this was kept).
    var pageSizes: [CGSize]?

    init(id: UUID, title: String, category: ScanCategory, date: Date, kind: String, paper: String,
         dpi: Int, widthPx: Int, heightPx: Int, pageCount: Int, pageSizes: [CGSize]? = nil) {
        self.id = id; self.title = title; self.category = category; self.date = date; self.kind = kind
        self.paper = paper; self.dpi = dpi; self.widthPx = widthPx; self.heightPx = heightPx; self.pageCount = pageCount
        self.pageSizes = pageSizes
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        category = (try? c.decode(ScanCategory.self, forKey: .category)) ?? .other
        date = try c.decode(Date.self, forKey: .date)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "scan"
        paper = (try? c.decode(String.self, forKey: .paper)) ?? ""
        dpi = (try? c.decode(Int.self, forKey: .dpi)) ?? 0
        widthPx = (try? c.decode(Int.self, forKey: .widthPx)) ?? 0
        heightPx = (try? c.decode(Int.self, forKey: .heightPx)) ?? 0
        pageCount = (try? c.decode(Int.self, forKey: .pageCount)) ?? 1
        pageSizes = try? c.decode([CGSize].self, forKey: .pageSizes)
    }
}

/// One page to put into a document: its image file, PDF size and recognized text (if known).
struct PageSource: Sendable {
    var image: URL
    var size: CGSize
    var lines: [OCRLine]?
}

/// Scans live in Documents/<title> [id]/ (visible in the Files app):
/// page-1.jpg … page-N.jpg, scan.pdf (all pages, with an invisible text layer once text is read),
/// thumb.jpg, scan.json, text.txt and ocr.json (text lines with their positions).
@MainActor
@Observable
final class ScanStore {
    private(set) var scans: [SavedScan] = []
    /// Recognized text of each scan (for search), filled in after saving.
    private(set) var texts: [UUID: String] = [:]
    /// Scans whose text is being read right now.
    private(set) var reading: Set<UUID> = []

    nonisolated static var root: URL {
        #if DEBUG
        // UI tests use their own library, so running them on a phone never touches real scans.
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            let d = FileManager.default.temporaryDirectory.appendingPathComponent("UITestLibrary")
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
        #endif
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() { reload() }

    // MARK: Paths

    nonisolated static func folderName(_ s: SavedScan) -> String {
        let safe = s.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        return "\(safe) [\(s.id.uuidString.prefix(6))]"
    }

    nonisolated static func folder(_ s: SavedScan) -> URL { root.appendingPathComponent(folderName(s)) }
    func folder(for s: SavedScan) -> URL { Self.folder(s) }
    func pdfURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("scan.pdf") }
    func thumbURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("thumb.jpg") }
    func textURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("text.txt") }
    nonisolated static func ocrURL(_ s: SavedScan) -> URL { folder(s).appendingPathComponent("ocr.json") }

    /// Page images in order (also reads scans saved before multi-page support).
    nonisolated static func pageURLs(_ s: SavedScan) -> [URL] {
        let dir = folder(s)
        let old = dir.appendingPathComponent("page.jpg")
        if FileManager.default.fileExists(atPath: old.path) { return [old] }
        return (1...max(1, s.pageCount)).map { dir.appendingPathComponent("page-\($0).jpg") }
    }
    func pageURLs(_ s: SavedScan) -> [URL] { Self.pageURLs(s) }

    /// A copy of the PDF named after the scan, for sharing.
    func sharePDF(_ s: SavedScan) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(s.id.uuidString)")
        let url = dir.appendingPathComponent(Self.safeFileName(s.title) + ".pdf")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: pdfURL(s), to: url)
        }
        return url
    }

    nonisolated static func safeFileName(_ t: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let s = t.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Scan" : s
    }

    private func dropShareCopy(_ s: SavedScan) {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("share-\(s.id.uuidString)"))
    }

    // MARK: Library

    func reload() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        var out = [SavedScan]()
        for d in dirs {
            if let data = try? Data(contentsOf: d.appendingPathComponent("scan.json")),
               let s = try? JSONDecoder().decode(SavedScan.self, from: data) {
                out.append(s)
            }
        }
        scans = out.sorted { $0.date > $1.date }
        for s in scans where texts[s.id] == nil {
            if let t = try? String(contentsOf: textURL(s), encoding: .utf8) { texts[s.id] = t }
        }
    }

    func text(_ s: SavedScan) -> String? {
        texts[s.id] ?? (try? String(contentsOf: textURL(s), encoding: .utf8))
    }

    func matches(_ s: SavedScan, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        if s.title.localizedCaseInsensitiveContains(q) || s.category.rawValue.localizedCaseInsensitiveContains(q) { return true }
        return text(s)?.localizedCaseInsensitiveContains(q) ?? false
    }

    func delete(_ s: SavedScan) {
        try? FileManager.default.removeItem(at: folder(for: s))
        dropShareCopy(s)
        texts[s.id] = nil
        reload()
    }

    func update(_ s: SavedScan, title: String, category: ScanCategory) {
        var n = s
        n.title = title.isEmpty ? s.title : title
        n.category = category
        let old = folder(for: s), new = folder(for: n)
        if old != new { try? FileManager.default.moveItem(at: old, to: new) }
        if let data = try? JSONEncoder().encode(n) { try? data.write(to: new.appendingPathComponent("scan.json")) }
        dropShareCopy(s)
        reload()
    }

    // MARK: Text (search + searchable PDF)

    /// Reads the text of every page (Vision, on device), keeps it for search and adds an
    /// invisible text layer to the PDF so the text can be selected and searched in any PDF app.
    func recognizeText(_ s: SavedScan) async -> String {
        if let t = text(s), FileManager.default.fileExists(atPath: Self.ocrURL(s).path) { return t }
        reading.insert(s.id)
        defer { reading.remove(s.id) }
        let t = await Task.detached(priority: .userInitiated) { () -> String in
            let urls = Self.pageURLs(s)
            let lines = urls.map { u in UIImage(contentsOfFile: u.path)?.cgImage.map(TextRecognizer.lines(in:)) ?? [] }
            let text = TextRecognizer.join(lines.map { $0.map(\.text).joined(separator: "\n") })
            let dir = Self.folder(s)
            try? JSONEncoder().encode(lines).write(to: Self.ocrURL(s))
            try? text.write(to: dir.appendingPathComponent("text.txt"), atomically: true, encoding: .utf8)
            let sizes = Self.pageSizes(s)
            let sources = zip(urls, sizes).enumerated().map { PageSource(image: $1.0, size: $1.1, lines: lines[$0]) }
            try? Self.buildPDF(sources).write(to: dir.appendingPathComponent("scan.pdf"))
            return text
        }.value
        texts[s.id] = t
        dropShareCopy(s)
        return t
    }

    /// Headings, paragraphs and tables of the scan (read once, then kept in blocks.json).
    func blocks(_ s: SavedScan) async -> [DocBlock] {
        let url = Self.folder(s).appendingPathComponent("blocks.json")
        if let d = try? Data(contentsOf: url), let b = try? JSONDecoder().decode([DocBlock].self, from: d) { return b }
        let urls = pageURLs(s)
        let blocks = await DocAnalyzer.analyze(urls.compactMap { UIImage(contentsOfFile: $0.path)?.cgImage })
        try? JSONEncoder().encode(blocks).write(to: url)
        return blocks
    }

    /// The pages as they look (for To Word), kept with the scan once read. Edits made in the app are saved here.
    func layout(_ s: SavedScan) async -> LDoc {
        let url = Self.folder(s).appendingPathComponent("layout.json")
        if let d = try? Data(contentsOf: url), let l = try? JSONDecoder().decode(LDoc.self, from: d) { return l }
        let pages = zip(pageURLs(s), Self.pageSizes(s)).compactMap { u, size -> (CGImage, CGSize)? in
            UIImage(contentsOfFile: u.path)?.cgImage.map { ($0, size) }
        }
        let doc = await LayoutAnalyzer.analyze(pages)
        try? JSONEncoder().encode(doc).write(to: url)
        return doc
    }

    nonisolated static func saveLayout(_ s: SavedScan, _ doc: LDoc) {
        try? JSONEncoder().encode(doc).write(to: folder(s).appendingPathComponent("layout.json"), options: .atomic)
    }

    /// The spreadsheet version (for To Excel), made from the layout once, then edited in the app.
    func sheets(_ s: SavedScan) async -> [LSheet] {
        let url = Self.folder(s).appendingPathComponent("sheets.json")
        if let d = try? Data(contentsOf: url), let l = try? JSONDecoder().decode([LSheet].self, from: d) { return l }
        let sheets = XlsxLayoutWriter.sheets(await layout(s))
        try? JSONEncoder().encode(sheets).write(to: url)
        return sheets
    }

    nonisolated static func saveSheets(_ s: SavedScan, _ sheets: [LSheet]) {
        try? JSONEncoder().encode(sheets).write(to: folder(s).appendingPathComponent("sheets.json"), options: .atomic)
    }

    /// Writes a file for sharing (in a fresh temporary folder, named after the scan).
    nonisolated static func exportFile(_ data: Data, name: String, ext: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safeFileName(name) + "." + ext)
        return (try? data.write(to: url)) != nil ? url : nil
    }

    nonisolated static func ocrLines(_ s: SavedScan) -> [[OCRLine]]? {
        guard let d = try? Data(contentsOf: ocrURL(s)) else { return nil }
        return try? JSONDecoder().decode([[OCRLine]].self, from: d)
    }

    /// PDF page sizes in points: kept in the metadata, else read from the PDF, else from pixels and dpi.
    nonisolated static func pageSizes(_ s: SavedScan) -> [CGSize] {
        if let p = s.pageSizes, p.count == s.pageCount { return p }
        if let doc = PDFDocument(url: folder(s).appendingPathComponent("scan.pdf")), doc.pageCount == s.pageCount {
            return (0..<doc.pageCount).map { doc.page(at: $0)?.bounds(for: .mediaBox).size ?? CGSize(width: 595, height: 842) }
        }
        let dpi = Double(max(72, s.dpi))
        return pageURLs(s).map { u in
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double
            else { return CGSize(width: 595, height: 842) }
            return CGSize(width: w * 72 / dpi, height: h * 72 / dpi)
        }
    }

    nonisolated static func sources(_ s: SavedScan) -> [PageSource] {
        let ocr = ocrLines(s)
        return zip(pageURLs(s), pageSizes(s)).enumerated().map { i, p in
            PageSource(image: p.0, size: p.1, lines: ocr.flatMap { i < $0.count ? $0[i] : nil })
        }
    }

    // MARK: Writing

    /// Saves new pages (from the camera or an import).
    nonisolated static func write(pages: [CGImage], meta: SavedScan, pageInches: [CGSize?]) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var sources = [PageSource]()
        let dpi = Double(max(72, meta.dpi))
        for (i, img) in pages.enumerated() {
            let u = tmp.appendingPathComponent("p\(i).jpg")
            guard writeJPEG(img, to: u, quality: 0.9, dpi: dpi) else { throw CocoaError(.fileWriteUnknown) }
            let inch = i < pageInches.count ? pageInches[i] : nil
            let size = inch.map { CGSize(width: $0.width * 72, height: $0.height * 72) }
                ?? CGSize(width: Double(img.width) * 72 / dpi, height: Double(img.height) * 72 / dpi)
            sources.append(PageSource(image: u, size: size, lines: nil))
        }
        try assemble(meta: meta, pages: sources)
    }

    /// Writes a document from page sources into the scan's folder (replacing it if it exists):
    /// page JPEGs, PDF (with a text layer where text is known), thumbnail, metadata and text.
    nonisolated static func assemble(meta: SavedScan, pages: [PageSource]) throws {
        guard !pages.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let fm = FileManager.default
        let tmp = root.appendingPathComponent(".build-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        do {
            var placed = [PageSource]()
            for (i, p) in pages.enumerated() {
                let u = tmp.appendingPathComponent("page-\(i + 1).jpg")
                try fm.copyItem(at: p.image, to: u)
                placed.append(PageSource(image: u, size: p.size, lines: p.lines))
            }
            if let first = UIImage(contentsOfFile: placed[0].image.path) {
                let tw = 360.0, th = tw * first.size.height / max(1, first.size.width)
                let thumb = UIGraphicsImageRenderer(size: CGSize(width: tw, height: th)).image { _ in
                    first.draw(in: CGRect(x: 0, y: 0, width: tw, height: th))
                }
                try thumb.jpegData(compressionQuality: 0.8)?.write(to: tmp.appendingPathComponent("thumb.jpg"))
            }
            try buildPDF(placed).write(to: tmp.appendingPathComponent("scan.pdf"))
            if placed.allSatisfy({ $0.lines != nil }) {
                let lines = placed.map { $0.lines ?? [] }
                try JSONEncoder().encode(lines).write(to: tmp.appendingPathComponent("ocr.json"))
                try TextRecognizer.join(lines.map { $0.map(\.text).joined(separator: "\n") })
                    .write(to: tmp.appendingPathComponent("text.txt"), atomically: true, encoding: .utf8)
            }
            var m = meta
            m.pageCount = placed.count
            m.pageSizes = placed.map(\.size)
            let enc = JSONEncoder()
            enc.outputFormatting = .prettyPrinted
            try enc.encode(m).write(to: tmp.appendingPathComponent("scan.json"))
            let dest = folder(m)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tmp, to: dest)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// One PDF page per source at its size; recognized text is drawn invisibly over the image
    /// (selectable and searchable, like a scanner's "searchable PDF").
    nonisolated static func buildPDF(_ pages: [PageSource], maxSide: CGFloat? = nil, quality: CGFloat = 0.85) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        return renderer.pdfData { ctx in
            for p in pages {
                let rect = CGRect(origin: .zero, size: p.size)
                ctx.beginPage(withBounds: rect, pageInfo: [:])
                autoreleasepool {
                    guard var img = UIImage(contentsOfFile: p.image.path) else { return }
                    if let m = maxSide, max(img.size.width, img.size.height) > m {
                        let k = m / max(img.size.width, img.size.height)
                        let sz = CGSize(width: (img.size.width * k).rounded(), height: (img.size.height * k).rounded())
                        let f = UIGraphicsImageRendererFormat(); f.scale = 1
                        img = UIGraphicsImageRenderer(size: sz, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: sz)) }
                    }
                    // JPEG inside the PDF keeps files small.
                    if let d = img.jpegData(compressionQuality: quality), let j = UIImage(data: d) { j.draw(in: rect) }
                }
                if let lines = p.lines { drawInvisibleText(lines, in: rect, ctx: ctx.cgContext) }
            }
        }
    }

    nonisolated static func drawInvisibleText(_ lines: [OCRLine], in rect: CGRect, ctx cg: CGContext) {
        cg.saveGState()
        // Vision boxes have their origin at the bottom left.
        cg.translateBy(x: 0, y: rect.height)
        cg.scaleBy(x: 1, y: -1)
        cg.setTextDrawingMode(.invisible)
        for l in lines {
            let r = CGRect(x: l.x * rect.width, y: l.y * rect.height, width: l.w * rect.width, height: l.h * rect.height)
            guard r.width > 1, r.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, r.height * 0.8, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [.font: font]))
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            guard w > 0 else { continue }
            cg.saveGState()
            cg.translateBy(x: r.minX, y: r.minY + r.height * 0.2)
            cg.scaleBy(x: r.width / w, y: 1)
            cg.textPosition = .zero
            CTLineDraw(line, cg)
            cg.restoreGState()
        }
        cg.restoreGState()
    }

    nonisolated static func writeJPEG(_ image: CGImage, to url: URL, quality: Double, dpi: Double? = nil) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let d = dpi, d > 0 { props[kCGImagePropertyDPIWidth] = d; props[kCGImagePropertyDPIHeight] = d }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    // MARK: PDF tools

    /// Keeps the pages at `order` (indices into the current pages), in that order: reorders and deletes.
    func arrange(_ s: SavedScan, order: [Int]) async throws {
        try await Task.detached {
            let src = Self.sources(s)
            try Self.assemble(meta: s, pages: order.filter { src.indices.contains($0) }.map { src[$0] })
        }.value
        dropShareCopy(s)
        reload()
    }

    /// Copies some pages into a new scan.
    func extract(_ s: SavedScan, pages: [Int], title: String) async throws -> SavedScan {
        var m = s
        m.id = UUID(); m.title = title; m.date = Date()
        let meta = m
        try await Task.detached {
            let src = Self.sources(s)
            try Self.assemble(meta: meta, pages: pages.filter { src.indices.contains($0) }.map { src[$0] })
        }.value
        reload()
        return scans.first { $0.id == meta.id } ?? meta
    }

    /// Joins several scans, in the given order, into a new scan.
    func merge(_ list: [SavedScan], title: String) async throws -> SavedScan {
        guard let first = list.first else { throw CocoaError(.fileWriteUnknown) }
        var m = first
        m.id = UUID(); m.title = title; m.date = Date(); m.kind = "scan"
        let meta = m
        try await Task.detached {
            try Self.assemble(meta: meta, pages: list.flatMap { Self.sources($0) })
        }.value
        reload()
        return scans.first { $0.id == meta.id } ?? meta
    }

    /// Replaces one page's image (e.g. after signing); its text stays.
    func replacePage(_ s: SavedScan, index: Int, with image: CGImage) async throws {
        try await Task.detached {
            var src = Self.sources(s)
            guard src.indices.contains(index) else { return }
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("edit-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: u) }
            guard Self.writeJPEG(image, to: u, quality: 0.9, dpi: Double(s.dpi)) else { throw CocoaError(.fileWriteUnknown) }
            src[index].image = u
            try Self.assemble(meta: s, pages: src)
        }.value
        dropShareCopy(s)
        reload()
    }

    enum Compression: String, CaseIterable, Identifiable {
        case small = "Small", medium = "Medium", large = "Original"
        var id: String { rawValue }
        var maxSide: CGFloat? { self == .small ? 1300 : self == .medium ? 2000 : nil }
        var quality: CGFloat { self == .small ? 0.45 : self == .medium ? 0.65 : 0.85 }
    }

    /// A smaller copy of the PDF for sharing (text layer kept).
    nonisolated static func exportCompressed(_ s: SavedScan, _ c: Compression) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("compress-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safeFileName(s.title) + ".pdf")
        do { try buildPDF(sources(s), maxSide: c.maxSide, quality: c.quality).write(to: url) } catch { return nil }
        return url
    }

    /// A password-protected copy of the PDF for sharing (needed to open it, and to print or copy).
    nonisolated static func exportLocked(_ s: SavedScan, password: String) -> URL? {
        guard let doc = PDFDocument(url: folder(s).appendingPathComponent("scan.pdf")) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safeFileName(s.title) + " (locked).pdf")
        let ok = doc.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password])
        return ok ? url : nil
    }

    nonisolated static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}

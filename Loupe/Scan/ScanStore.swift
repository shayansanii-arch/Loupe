import SwiftUI
import UIKit
import ImageIO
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

    init(id: UUID, title: String, category: ScanCategory, date: Date, kind: String, paper: String,
         dpi: Int, widthPx: Int, heightPx: Int, pageCount: Int) {
        self.id = id; self.title = title; self.category = category; self.date = date; self.kind = kind
        self.paper = paper; self.dpi = dpi; self.widthPx = widthPx; self.heightPx = heightPx; self.pageCount = pageCount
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
    }
}

/// Scans live in Documents/<title> [id]/ (visible in the Files app):
/// page-1.jpg … page-N.jpg, scan.pdf (all pages), thumb.jpg, scan.json.
@MainActor
@Observable
final class ScanStore {
    private(set) var scans: [SavedScan] = []

    nonisolated static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() { reload() }

    nonisolated static func folderName(_ s: SavedScan) -> String {
        let safe = s.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        return "\(safe) [\(s.id.uuidString.prefix(6))]"
    }

    func folder(for s: SavedScan) -> URL { Self.root.appendingPathComponent(Self.folderName(s)) }
    func pdfURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("scan.pdf") }
    func thumbURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("thumb.jpg") }
    func textURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("text.txt") }

    /// Recognized text of each scan (for search), filled in after saving.
    private(set) var texts: [UUID: String] = [:]

    func text(_ s: SavedScan) -> String? {
        texts[s.id] ?? (try? String(contentsOf: textURL(s), encoding: .utf8))
    }

    func setText(_ t: String, for s: SavedScan) {
        try? t.write(to: textURL(s), atomically: true, encoding: .utf8)
        texts[s.id] = t
    }

    func matches(_ s: SavedScan, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        if s.title.localizedCaseInsensitiveContains(q) || s.category.rawValue.localizedCaseInsensitiveContains(q) { return true }
        return text(s)?.localizedCaseInsensitiveContains(q) ?? false
    }

    /// Reads the text of the scan's pages (Vision, on device) and keeps it for search.
    func recognizeText(_ s: SavedScan) async -> String {
        if let t = text(s), !t.isEmpty { return t }
        let urls = pageURLs(s)
        let t = await Task.detached(priority: .userInitiated) {
            TextRecognizer.recognize(urls.compactMap { UIImage(contentsOfFile: $0.path)?.cgImage })
        }.value
        setText(t, for: s)
        return t
    }

    /// Page images in order (also reads scans saved before multi-page support).
    func pageURLs(_ s: SavedScan) -> [URL] {
        let dir = folder(for: s)
        let old = dir.appendingPathComponent("page.jpg")
        if FileManager.default.fileExists(atPath: old.path) { return [old] }
        return (1...max(1, s.pageCount)).map { dir.appendingPathComponent("page-\($0).jpg") }
    }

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

    /// Writes all pages as JPEGs, one multi-page PDF (real paper size when known), a thumbnail and metadata.
    nonisolated static func write(pages: [CGImage], meta: SavedScan, pageInches: [CGSize?]) throws {
        let dir = root.appendingPathComponent(folderName(meta))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, img) in pages.enumerated() {
            guard writeJPEG(img, to: dir.appendingPathComponent("page-\(i + 1).jpg"), quality: 0.9, dpi: Double(meta.dpi))
            else { throw CocoaError(.fileWriteUnknown) }
        }
        if let first = pages.first {
            let tw = 360.0, th = tw * Double(first.height) / Double(first.width)
            let thumb = UIGraphicsImageRenderer(size: CGSize(width: tw, height: th)).image { _ in
                UIImage(cgImage: first).draw(in: CGRect(x: 0, y: 0, width: tw, height: th))
            }
            try thumb.jpegData(compressionQuality: 0.8)?.write(to: dir.appendingPathComponent("thumb.jpg"))
        }
        // PDF: each page at its paper size (points = inches * 72); unknown size -> from pixels at the saved dpi.
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let pdf = renderer.pdfData { ctx in
            for (i, img) in pages.enumerated() {
                let inch = i < pageInches.count ? pageInches[i] : nil
                let dpi = Double(max(72, meta.dpi))
                let size = inch.map { CGSize(width: $0.width * 72, height: $0.height * 72) }
                    ?? CGSize(width: Double(img.width) * 72 / dpi, height: Double(img.height) * 72 / dpi)
                let rect = CGRect(origin: .zero, size: size)
                ctx.beginPage(withBounds: rect, pageInfo: [:])
                // JPEG-compress inside the PDF to keep files small.
                if let data = UIImage(cgImage: img).jpegData(compressionQuality: 0.85), let ui = UIImage(data: data) {
                    ui.draw(in: rect)
                }
            }
        }
        try pdf.write(to: dir.appendingPathComponent("scan.pdf"))
        let enc = JSONEncoder()
        enc.outputFormatting = .prettyPrinted
        try enc.encode(meta).write(to: dir.appendingPathComponent("scan.json"))
    }

    nonisolated static func writeJPEG(_ image: CGImage, to url: URL, quality: Double, dpi: Double? = nil) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let d = dpi, d > 0 { props[kCGImagePropertyDPIWidth] = d; props[kCGImagePropertyDPIHeight] = d }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    func delete(_ s: SavedScan) {
        try? FileManager.default.removeItem(at: folder(for: s))
        reload()
    }

    func update(_ s: SavedScan, title: String, category: ScanCategory) {
        var n = s
        n.title = title.isEmpty ? s.title : title
        n.category = category
        let old = folder(for: s), new = folder(for: n)
        if old != new { try? FileManager.default.moveItem(at: old, to: new) }
        if let data = try? JSONEncoder().encode(n) { try? data.write(to: new.appendingPathComponent("scan.json")) }
        reload()
    }
}

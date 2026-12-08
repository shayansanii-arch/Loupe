import SwiftUI
import UIKit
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
}

/// Scans live in Documents/<title> <id>/ (visible in the Files app): page.jpg, scan.pdf, thumb.jpg, scan.json.
@MainActor
@Observable
final class ScanStore {
    private(set) var scans: [SavedScan] = []

    nonisolated static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() { reload() }

    func folder(for s: SavedScan) -> URL {
        Self.root.appendingPathComponent(Self.folderName(s))
    }

    nonisolated static func folderName(_ s: SavedScan) -> String {
        let safe = s.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        return "\(safe) [\(s.id.uuidString.prefix(6))]"
    }

    func imageURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("page.jpg") }
    func pdfURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("scan.pdf") }
    func thumbURL(_ s: SavedScan) -> URL { folder(for: s).appendingPathComponent("thumb.jpg") }

    func reload() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        var out = [SavedScan]()
        for d in dirs {
            let meta = d.appendingPathComponent("scan.json")
            if let data = try? Data(contentsOf: meta), let s = try? JSONDecoder().decode(SavedScan.self, from: data) {
                out.append(s)
            }
        }
        scans = out.sorted { $0.date > $1.date }
    }

    /// Writes JPEG, PDF (real paper size when known), thumbnail and metadata.
    nonisolated static func write(image: CGImage, meta: SavedScan, pageInches: CGSize?) throws {
        let dir = root.appendingPathComponent(folderName(meta))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = Stitcher.writeJPEG(image, to: dir.appendingPathComponent("page.jpg"), quality: 0.9, dpi: Double(meta.dpi))
        // Thumbnail
        let tw = 360.0
        let th = tw * Double(image.height) / Double(image.width)
        let ui = UIImage(cgImage: image)
        let thumb = UIGraphicsImageRenderer(size: CGSize(width: tw, height: th)).image { _ in
            ui.draw(in: CGRect(x: 0, y: 0, width: tw, height: th))
        }
        try thumb.jpegData(compressionQuality: 0.8)?.write(to: dir.appendingPathComponent("thumb.jpg"))
        // PDF in points (72 per inch).
        let size = pageInches.map { CGSize(width: $0.width * 72, height: $0.height * 72) }
            ?? CGSize(width: Double(image.width) * 72 / Double(max(1, meta.dpi)), height: Double(image.height) * 72 / Double(max(1, meta.dpi)))
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { ctx in
            ctx.beginPage()
            ui.draw(in: CGRect(origin: .zero, size: size))
        }
        try pdf.write(to: dir.appendingPathComponent("scan.pdf"))
        let enc = JSONEncoder()
        enc.outputFormatting = .prettyPrinted
        try enc.encode(meta).write(to: dir.appendingPathComponent("scan.json"))
    }

    func delete(_ s: SavedScan) {
        try? FileManager.default.removeItem(at: folder(for: s))
        reload()
    }

    func rename(_ s: SavedScan, title: String, category: ScanCategory) {
        var n = s
        n.title = title
        n.category = category
        let old = folder(for: s), new = folder(for: n)
        if old != new { try? FileManager.default.moveItem(at: old, to: new) }
        if let data = try? JSONEncoder().encode(n) { try? data.write(to: new.appendingPathComponent("scan.json")) }
        reload()
    }
}

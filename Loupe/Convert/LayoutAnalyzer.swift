import UIKit
import Vision

// MARK: - Model: a page as it looks (positions in points from the top-left of the page)

struct LDoc: Codable, Sendable {
    var pages: [LPage]
    var isEmpty: Bool { pages.allSatisfy { $0.items.isEmpty } }
    var tables: [LTable] { pages.flatMap { $0.items.compactMap(\.table) } }
}

struct LPage: Codable, Sendable {
    var width: Double
    var height: Double
    /// Left and right edges of the content: the margins of the Word page.
    var left: Double
    var right: Double
    var items: [LItem]
}

struct LItem: Codable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case text, list, table, image, rule }
    enum Align: String, Codable, Sendable { case left, center, right }

    var id = UUID()
    var kind: Kind
    var top: Double
    var bottom: Double
    var x0: Double
    var x1: Double
    /// Text: the first piece starts at the indent; the others follow a tab stop.
    var segments: [LSeg] = []
    var size: Double = 11
    var bold = false
    var align: Align = .left
    /// A line under the paragraph (section headings in a CV, for example).
    var ruleBelow = false
    var table: LTable?
    /// JPEG of a photo, stamp, logo or signature.
    var image: Data?
    /// The image lies over text (a stamp): it floats in front instead of pushing text aside.
    var overText = false
    /// How many lines of the scan the paragraph took.
    var lines: Int? = 1

    var text: String { segments.map(\.text).joined(separator: "\t") }
}

struct LSeg: Codable, Sendable {
    var text: String
    /// Tab stop (points from the page's left edge); for a right tab, where the text ends.
    var x: Double
    var rightAligned = false
}

struct LTable: Codable, Sendable {
    /// Column and row boundaries in points (count + 1 values each).
    var colX: [Double]
    var rowY: [Double]
    var cells: [LCell]
    var rows: Int { rowY.count - 1 }
    var cols: Int { colX.count - 1 }

    /// The table as plain rows (merged cells repeat nothing).
    var grid: [[String]] {
        var g = Array(repeating: Array(repeating: "", count: cols), count: rows)
        for c in cells where c.r < rows && c.c < cols { g[c.r][c.c] = c.text.replacingOccurrences(of: "\n", with: " ") }
        return g
    }
}

struct LCell: Codable, Sendable {
    var r: Int
    var c: Int
    var rs: Int
    var cs: Int
    var text: String
    var size: Double
    var bold: Bool
    var right: Bool? = nil
}

// MARK: - Analysis

/// Reads where things are on a page: text lines (size, bold, alignment, tab columns), tables with
/// merged cells, ruled lines, and pictures (photos, stamps, signatures). Everything runs on the device.
enum LayoutAnalyzer {
    /// Height of a recognized line divided by its font size (measured on rendered pages).
    static var lineToFont = 1.2

    static func analyze(_ pages: [(CGImage, CGSize)]) async -> LDoc {
        var out = [LPage]()
        for (img, size) in pages { out.append(await page(img, size: size)) }
        return LDoc(pages: out)
    }

    private struct Line {
        var text: String
        var x0, x1, top, bottom: Double
        var bold = false
        var h: Double { bottom - top }
        var mid: Double { (top + bottom) / 2 }
    }

    static func page(_ img: CGImage, size: CGSize) async -> LPage {
        let W = Double(size.width), H = Double(size.height)
        var lines = TextRecognizer.lines(in: img).map { l in
            Line(text: l.text, x0: Double(l.x) * W, x1: Double(l.x + l.w) * W,
                 top: (1 - Double(l.y + l.h)) * H, bottom: (1 - Double(l.y)) * H)
        }
        let ink = InkMap(img)
        let sx = Double(ink.w) / W, sy = Double(ink.h) / H

        // Bold: strokes clearly thicker (for the line's height) than in ordinary text.
        let stroke = lines.map { ink.stroke(x0: $0.x0 * sx, x1: $0.x1 * sx, y0: $0.top * sy, y1: $0.bottom * sy) }
        let ref = percentile(zip(lines, stroke).filter { $0.0.text.count >= 6 && $0.1 > 0 }.map(\.1), 0.3) ?? 0
        for i in lines.indices where ref > 0 { lines[i].bold = stroke[i] > ref * 1.17 }

        var items = [LItem]()

        // Tables (iOS 26).
        var tableBoxes = [CGRect]()
        if #available(iOS 26.0, *) {
            for t in await tables(img, W: W, H: H, lines: lines) {
                items.append(t.item)
                tableBoxes.append(t.box)
            }
        }
        func inTable(_ x: Double, _ y: Double) -> Bool {
            tableBoxes.contains { $0.insetBy(dx: -6, dy: -6).contains(CGPoint(x: x, y: y)) }
        }
        let textLines = lines.filter { !inTable(($0.x0 + $0.x1) / 2, $0.mid) }

        // Ruled lines and pictures from what is left once text is taken away.
        let boxes = lines.map { CGRect(x: $0.x0 * sx, y: $0.top * sy, width: ($0.x1 - $0.x0) * sx, height: $0.h * sy) }
        let found = ink.shapes(textBoxes: boxes)
        var rules = found.rules.map { r in (y: Double(r.y) / sy, x0: Double(r.x0) / sx, x1: Double(r.x1) / sx) }
            .filter { !inTable(($0.x0 + $0.x1) / 2, $0.y) }
        for p in found.pictures {
            // A little margin: text taken away near the edge can eat into a stamp's ring.
            let r = CGRect(x: Double(p.minX) / sx, y: Double(p.minY) / sy, width: Double(p.width) / sx, height: Double(p.height) / sy)
                .insetBy(dx: -(Double(p.width) / sx * 0.06 + 2), dy: -(Double(p.height) / sy * 0.06 + 2))
                .intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard let data = crop(img, r, page: size) else { continue }
            var it = LItem(kind: .image, top: r.minY, bottom: r.maxY, x0: r.minX, x1: r.maxX)
            it.image = data
            let covered = lines.filter { r.intersects(CGRect(x: $0.x0, y: $0.top, width: $0.x1 - $0.x0, height: $0.h)) }.count
            it.overText = covered >= 2 || tableBoxes.contains { $0.intersects(r) }
            items.append(it)
        }

        // Content edges = Word margins.
        let xs = textLines.map(\.x0) + items.map(\.x0)
        let xe = textLines.map(\.x1) + items.map(\.x1)
        let left = max(18, (xs.min() ?? W * 0.1) - 1)
        let right = min(W - 18, (xe.max() ?? W * 0.9) + 1)
        let width = max(1, right - left)

        // Rows: lines whose heights overlap sit on one row.
        var rows = [[Line]]()
        for l in textLines.sorted(by: { $0.top < $1.top }) {
            if let i = rows.indices.last, let ref = rows[i].first,
               min(l.bottom, ref.bottom) - max(l.top, ref.top) > 0.5 * min(l.h, ref.h) {
                rows[i].append(l)
            } else {
                rows.append([l])
            }
        }

        // Each row becomes a paragraph; then lines of one paragraph are joined.
        var paras = [LItem]()
        for row in rows {
            let r = row.sorted { $0.x0 < $1.x0 }
            // Pieces close together belong to one piece of text.
            var pieces = [Line]()
            for l in r {
                if var last = pieces.last, l.x0 - last.x1 < max(l.h, last.h) * 1.2 {
                    last.text += " " + l.text; last.x1 = l.x1; last.bold = last.bold && l.bold
                    last.top = min(last.top, l.top); last.bottom = max(last.bottom, l.bottom)
                    pieces[pieces.count - 1] = last
                } else {
                    pieces.append(l)
                }
            }
            guard let first = pieces.first else { continue }
            let h = median(r.map(\.h)) ?? first.h
            var p = LItem(kind: .text, top: r.map(\.top).min()!, bottom: r.map(\.bottom).max()!,
                          x0: first.x0, x1: pieces.last!.x1)
            p.size = fontSize(h)
            p.bold = first.bold
            var text = first.text
            if let m = text.first, "•·▪◦●-–*".contains(m), text.count > 2 {
                p.kind = .list
                text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            p.segments = [LSeg(text: text, x: first.x0)]
            for (k, q) in pieces.enumerated().dropFirst() {
                let last = k == pieces.count - 1
                if last && right - q.x1 < width * 0.05 {
                    p.segments.append(LSeg(text: q.text, x: right, rightAligned: true))
                } else {
                    p.segments.append(LSeg(text: q.text, x: q.x0))
                }
            }
            if pieces.count == 1 {
                let fromLeft = first.x0 - left, fromRight = right - first.x1
                if fromLeft > width * 0.12, abs(fromLeft - fromRight) < width * 0.06 { p.align = .center }
                else if fromRight < width * 0.03, fromLeft > width * 0.3 { p.align = .right }
            }
            paras.append(p)
        }
        paras = join(paras, width: width, left: left)

        // A ruled line just under a paragraph belongs to it; others stand alone.
        for i in paras.indices {
            let p = paras[i]
            let lh = p.bottom - p.top
            if let k = rules.firstIndex(where: { $0.y > p.top + lh * 0.5 && $0.y - p.bottom < max(10, lh * 1.3) && $0.x1 > p.x0 && $0.x0 < p.x1 + width * 0.5 }) {
                paras[i].ruleBelow = true
                rules.remove(at: k)
            }
        }
        for r in rules {
            items.append(LItem(kind: .rule, top: r.y, bottom: r.y + 1, x0: r.x0, x1: r.x1))
        }

        items += paras
        items.sort { $0.top < $1.top }
        return LPage(width: W, height: H, left: left, right: right, items: items)
    }

    static func fontSize(_ lineHeight: Double) -> Double {
        let s = lineHeight / lineToFont
        return min(48, max(6, (s * 2).rounded() / 2))
    }

    /// Joins rows that are lines of the same paragraph.
    private static func join(_ rows: [LItem], width: Double, left: Double) -> [LItem] {
        var out = [LItem]()
        for r in rows {
            if var p = out.last,
               p.segments.count == 1, r.segments.count == 1,
               p.align == .left, r.align == .left,
               r.kind == .text,                                  // a new bullet starts a new paragraph
               abs(p.size - r.size) <= max(1.5, p.size * 0.25),
               p.bold == r.bold,
               r.top - p.bottom < min(r.bottom - r.top, p.size * 1.2) * 0.75,
               abs(r.x0 - p.x0) < width * 0.03 || (p.kind == .list && r.x0 > p.x0 && r.x0 - p.x0 < width * 0.08),
               !(lastLineShort(p, width: width, left: left)) {
                var t = p.segments[0].text
                let n = r.segments[0].text
                if t.hasSuffix("-") && !t.hasSuffix(" -") { t.removeLast(); t += n } else { t += " " + n }
                p.segments[0].text = t
                p.bottom = r.bottom
                p.lines = (p.lines ?? 1) + 1
                p.size = min(p.size, r.size)
                p.x1 = max(p.x1, r.x1)
                out[out.count - 1] = p
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// A line that stops well before the right edge and ends a sentence ends its paragraph.
    private static func lastLineShort(_ p: LItem, width: Double, left: Double) -> Bool {
        guard let t = p.segments.first?.text, let c = t.last else { return false }
        return ".:!?".contains(c) && p.x1 - left < width * 0.7
    }

    private static func percentile(_ v: [Double], _ q: Double) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * q))]
    }

    private static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(); return s[s.count / 2]
    }

    /// Cuts a region out of the page image as JPEG.
    private static func crop(_ img: CGImage, _ r: CGRect, page: CGSize) -> Data? {
        let k = Double(img.width) / page.width
        let px = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
            .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard px.width > 4, px.height > 4, let c = img.cropping(to: px) else { return nil }
        let ui = UIImage(cgImage: c)
        let maxSide = 1400.0
        if max(px.width, px.height) > maxSide {
            let s = maxSide / max(px.width, px.height)
            let size = CGSize(width: (px.width * s).rounded(), height: (px.height * s).rounded())
            let f = UIGraphicsImageRendererFormat(); f.scale = 1
            return UIGraphicsImageRenderer(size: size, format: f).jpegData(withCompressionQuality: 0.85) { _ in
                ui.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return ui.jpegData(compressionQuality: 0.85)
    }

    // MARK: Tables

    @available(iOS 26.0, *)
    private static func tables(_ img: CGImage, W: Double, H: Double, lines: [Line]) async -> [(item: LItem, box: CGRect)] {
        var req = RecognizeDocumentsRequest()
        req.textRecognitionOptions.automaticallyDetectLanguage = true
        req.textRecognitionOptions.useLanguageCorrection = true
        guard let doc = try? await req.perform(on: img).first?.document else { return [] }
        var out = [(LItem, CGRect)]()
        for t in doc.tables {
            let nR = t.rows.count, nC = t.columns.count
            guard nR >= 2, nC >= 2 else { continue }
            func pts(_ b: NormalizedRect) -> CGRect {
                CGRect(x: b.origin.x * W, y: (1 - b.origin.y - b.height) * H, width: b.width * W, height: b.height * H)
            }
            let box = pts(t.boundingRegion.boundingBox)
            var colX = Array(repeating: Double.nan, count: nC + 1)
            var rowY = Array(repeating: Double.nan, count: nR + 1)
            var cells = [LCell]()
            var seen = Set<String>()
            for row in t.rows {
                for c in row {
                    let key = "\(c.rowRange.lowerBound),\(c.columnRange.lowerBound)"
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)
                    let r = pts(c.content.boundingRegion.boundingBox)
                    let r0 = c.rowRange.lowerBound, r1 = min(nR, c.rowRange.upperBound + 1)
                    let c0 = c.columnRange.lowerBound, c1 = min(nC, c.columnRange.upperBound + 1)
                    guard r0 < nR, c0 < nC else { continue }
                    colX[c0] = colX[c0].isNaN ? r.minX : min(colX[c0], r.minX)
                    colX[c1] = colX[c1].isNaN ? r.maxX : max(colX[c1], r.maxX)
                    rowY[r0] = rowY[r0].isNaN ? r.minY : min(rowY[r0], r.minY)
                    rowY[r1] = rowY[r1].isNaN ? r.maxY : max(rowY[r1], r.maxY)
                    let inside = lines.filter { r.insetBy(dx: -2, dy: -2).contains(CGPoint(x: ($0.x0 + $0.x1) / 2, y: $0.mid)) }
                    let text = c.content.text.transcript.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
                    cells.append(LCell(r: r0, c: c0, rs: r1 - r0, cs: c1 - c0, text: text,
                                       size: fontSize(median(inside.map(\.h)) ?? 12),
                                       bold: !inside.isEmpty && inside.filter(\.bold).count * 2 > inside.count))
                }
            }
            // One size for the table's text unless a cell is clearly different (OCR boxes vary with the letters).
            if let m = median(cells.map(\.size)) {
                for i in cells.indices where abs(cells[i].size - m) / m < 0.35 { cells[i].size = m }
            }
            // Boundaries: the table's box at the ends; missing ones evenly in between; always increasing.
            colX[0] = box.minX; colX[nC] = box.maxX
            rowY[0] = box.minY; rowY[nR] = box.maxY
            fill(&colX); fill(&rowY)
            var item = LItem(kind: .table, top: box.minY, bottom: box.maxY, x0: box.minX, x1: box.maxX)
            item.table = LTable(colX: colX, rowY: rowY, cells: cells)
            out.append((item, box))
        }
        return out
    }

    /// Fills unknown boundaries by interpolation and makes them strictly increasing.
    private static func fill(_ v: inout [Double]) {
        let n = v.count
        var i = 0
        while i < n {
            if v[i].isNaN {
                var j = i; while j < n && v[j].isNaN { j += 1 }
                let a = v[i - 1], b = j < n ? v[j] : a + Double(j - i + 1) * 20
                for k in i..<j { v[k] = a + (b - a) * Double(k - i + 1) / Double(j - i + 1) }
                i = j
            } else { i += 1 }
        }
        for k in 1..<n where v[k] <= v[k - 1] + 4 { v[k] = v[k - 1] + 4 }
    }
}

// MARK: - Ink

/// The page as a small black-and-white map of ink (dark or coloured pixels).
struct InkMap {
    let w: Int
    let h: Int
    private var ink: [UInt8]

    init(_ img: CGImage) {
        let w = min(1800, img.width)
        let h = max(1, Int((Double(img.height) * Double(w) / Double(img.width)).rounded()))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            ctx?.interpolationQuality = .medium
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Paper brightness: a bright percentile of the page.
        var hist = [Int](repeating: 0, count: 256)
        var lum = [UInt8](repeating: 0, count: w * h)
        var sat = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2])
            let l = (r * 299 + g * 587 + b * 114) / 1000
            lum[i] = UInt8(l)
            sat[i] = UInt8(max(r, g, b) - min(r, g, b))
            hist[l] += 1
        }
        var acc = 0, paper = 230
        for v in stride(from: 255, through: 0, by: -1) {
            acc += hist[v]
            if acc > w * h / 5 { paper = v; break }
        }
        let dark = Int(Double(paper) * 0.62), tint = Int(Double(paper) * 0.9)
        var m = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let l = Int(lum[i])
            if l < dark || (sat[i] > 55 && l < tint) { m[i] = 1 }
        }
        self.w = w; self.h = h; self.ink = m
    }

    func density(x0: Double, x1: Double, y0: Double, y1: Double) -> Double {
        let a = max(0, Int(x0)), b = min(w, Int(x1)), c = max(0, Int(y0 + (y1 - y0) * 0.1)), d = min(h, Int(y1 - (y1 - y0) * 0.1))
        guard b > a, d > c else { return 0 }
        var n = 0
        for y in c..<d { for x in a..<b where ink[y * w + x] == 1 { n += 1 } }
        return Double(n) / Double((b - a) * (d - c))
    }

    /// Typical width of the ink strokes (the median horizontal run through the middle of the line),
    /// divided by the line's height.
    func stroke(x0: Double, x1: Double, y0: Double, y1: Double) -> Double {
        let a = max(0, Int(x0)), b = min(w, Int(x1))
        let c = max(0, Int(y0 + (y1 - y0) * 0.25)), d = min(h, Int(y1 - (y1 - y0) * 0.25))
        guard b > a + 2, d > c, y1 > y0 else { return 0 }
        var runs = [Int]()
        for y in c..<d {
            var n = 0
            for x in a..<b {
                if ink[y * w + x] == 1 { n += 1 } else if n > 0 { runs.append(n); n = 0 }
            }
            if n > 0 { runs.append(n) }
        }
        // Stems only: long runs are horizontal bars or letters touching.
        let stems = runs.filter { Double($0) <= (y1 - y0) * 0.3 }
        guard stems.count >= 4 else { return 0 }
        return Double(stems.reduce(0, +)) / Double(stems.count) / (y1 - y0)
    }

    struct Rule { var y: Int; var x0: Int; var x1: Int }

    /// Thin long lines (rules, table borders) and blobs that are not text (photos, stamps, signatures).
    func shapes(textBoxes: [CGRect]) -> (rules: [Rule], pictures: [CGRect]) {
        var m = ink
        // Run lengths: how far each ink pixel's horizontal and vertical stretch goes.
        var hr = [Int32](repeating: 0, count: w * h), vr = [Int32](repeating: 0, count: w * h)
        for y in 0..<h {
            var x = 0
            while x < w {
                if m[y * w + x] == 1 {
                    var e = x; while e < w && m[y * w + e] == 1 { e += 1 }
                    for k in x..<e { hr[y * w + k] = Int32(e - x) }
                    x = e
                } else { x += 1 }
            }
        }
        for x in 0..<w {
            var y = 0
            while y < h {
                if m[y * w + x] == 1 {
                    var e = y; while e < h && m[e * w + x] == 1 { e += 1 }
                    for k in y..<e { vr[k * w + x] = Int32(e - y) }
                    y = e
                } else { y += 1 }
            }
        }
        let longH = Int32(Double(w) * 0.06), longV = Int32(Double(h) * 0.04), thin = Int32(max(3, w / 220))
        var hLine = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where m[i] == 1 {
            if hr[i] >= longH && vr[i] <= thin { hLine[i] = true; m[i] = 0 }
            else if vr[i] >= longV && hr[i] <= thin { m[i] = 0 }
        }
        // Horizontal rules: long runs of line pixels, rows close together merged.
        var rules = [Rule]()
        for y in 0..<h {
            var x = 0
            while x < w {
                if hLine[y * w + x] {
                    var e = x; while e < w && hLine[y * w + e] { e += 1 }
                    if e - x >= Int(Double(w) * 0.15) {
                        if let i = rules.lastIndex(where: { abs($0.y - y) <= Int(thin) + 1 && $0.x0 < e && x < $0.x1 }) {
                            rules[i].x0 = min(rules[i].x0, x); rules[i].x1 = max(rules[i].x1, e)
                        } else {
                            rules.append(Rule(y: y, x0: x, x1: e))
                        }
                    }
                    x = e
                } else { x += 1 }
            }
        }
        // Take text away.
        for b in textBoxes {
            let pad = b.height * 0.2
            let x0 = max(0, Int(b.minX - pad)), x1 = min(w, Int(b.maxX + pad))
            let y0 = max(0, Int(b.minY - pad)), y1 = min(h, Int(b.maxY + pad))
            guard x1 > x0, y1 > y0 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { m[y * w + x] = 0 } }
        }
        // Blobs on a coarse grid (cells of 4 px), each cell grown by one so strokes join up.
        let cs = 4, gw = (w + cs - 1) / cs, gh = (h + cs - 1) / cs
        var cnt = [Int32](repeating: 0, count: gw * gh)
        for y in 0..<h { for x in 0..<w where m[y * w + x] == 1 { cnt[(y / cs) * gw + x / cs] += 1 } }
        var g = [Bool](repeating: false, count: gw * gh)
        for y in 0..<gh { for x in 0..<gw where cnt[y * gw + x] >= 2 {
            for dy in -2...2 { for dx in -2...2 {
                let yy = y + dy, xx = x + dx
                if yy >= 0, yy < gh, xx >= 0, xx < gw { g[yy * gw + xx] = true }
            } }
        } }
        var seen = [Bool](repeating: false, count: gw * gh)
        var pics = [CGRect]()
        var stack = [Int]()
        for s in 0..<(gw * gh) where g[s] && !seen[s] {
            var minX = gw, minY = gh, maxX = 0, maxY = 0, inkCells = 0
            stack = [s]; seen[s] = true
            while let c = stack.popLast() {
                let x = c % gw, y = c / gw
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                if cnt[c] >= 2 { inkCells += 1 }
                for n in [c - 1, c + 1, c - gw, c + gw] where n >= 0 && n < gw * gh && g[n] && !seen[n] {
                    if (n == c - 1 && x == 0) || (n == c + 1 && x == gw - 1) { continue }
                    seen[n] = true; stack.append(n)
                }
            }
            let bw = maxX - minX + 1, bh = maxY - minY + 1
            let edge = 0.012
            guard Double(bw) >= Double(gw) * 0.05, Double(bh) >= Double(gh) * 0.03,
                  Double(bw * bh) <= Double(gw * gh) * 0.6,
                  Double(inkCells) / Double(bw * bh) >= 0.12
            else { continue }
            // Shadows and borders along the edge of the photo: touching an edge and thin or faint.
            let touches = Double(minX) <= Double(gw) * edge || Double(maxX) >= Double(gw) * (1 - edge)
                || Double(minY) <= Double(gh) * edge || Double(maxY) >= Double(gh) * (1 - edge)
            if touches && (Double(inkCells) / Double(bw * bh) < 0.45 || Double(min(bw, bh)) < Double(gw) * 0.06) { continue }
            // Back to pixels, without the growth margin.
            let r = CGRect(x: (minX + 2) * cs, y: (minY + 2) * cs, width: max(1, bw - 4) * cs, height: max(1, bh - 4) * cs)
            pics.append(r)
        }
        // Overlapping pictures become one.
        var merged = [CGRect]()
        for r in pics.sorted(by: { $0.width * $0.height > $1.width * $1.height }) {
            if let i = merged.firstIndex(where: { $0.intersects(r) }) { merged[i] = merged[i].union(r) } else { merged.append(r) }
        }
        return (rules, merged)
    }
}

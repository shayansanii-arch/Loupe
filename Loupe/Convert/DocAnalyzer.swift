import Foundation
import CoreGraphics
import Vision

/// Turns page images into headings, paragraphs, lists and tables (on device).
/// iOS 26+: Vision's document recognition (it understands tables). Older iOS: rebuilt from text lines.
enum DocAnalyzer {
    static func analyze(_ pages: [CGImage]) async -> [DocBlock] {
        var out = [DocBlock]()
        for (i, img) in pages.enumerated() {
            if i > 0 { out.append(.pageBreak) }
            if #available(iOS 26.0, *) {
                out += await structured(img)
            } else {
                out += fromLines(TextRecognizer.lines(in: img))
            }
        }
        // Drop a trailing page break and empty pages at the end.
        while case .pageBreak? = out.last { out.removeLast() }
        return out
    }

    @available(iOS 26.0, *)
    private static func structured(_ img: CGImage) async -> [DocBlock] {
        var req = RecognizeDocumentsRequest()
        req.textRecognitionOptions.automaticallyDetectLanguage = true
        req.textRecognitionOptions.useLanguageCorrection = true
        guard let obs = try? await req.perform(on: img), let doc = obs.first?.document else {
            return fromLines(TextRecognizer.lines(in: img))
        }
        // Each element with the top of its box (Vision: origin bottom-left, so larger y = higher).
        var items: [(top: CGFloat, left: CGFloat, block: DocBlock)] = []
        let tableBoxes = doc.tables.map { rect($0.boundingRegion.boundingBox) }
        func insideTable(_ r: CGRect) -> Bool {
            tableBoxes.contains { $0.insetBy(dx: -0.005, dy: -0.005).contains(CGPoint(x: r.midX, y: r.midY)) }
        }
        var listBoxes = [CGRect]()
        for l in doc.lists {
            let r = rect(l.boundingRegion.boundingBox)
            if insideTable(r) { continue }
            listBoxes.append(r)
            for (k, it) in l.items.enumerated() {
                let t = reflow(it.itemString)
                if !t.isEmpty { items.append((r.maxY - CGFloat(k) * 0.0001, r.minX, .listItem(t))) }
            }
        }
        if let title = doc.title {
            let r = rect(title.boundingRegion.boundingBox)
            let t = reflow(title.transcript)
            if !t.isEmpty, !insideTable(r) { items.append((r.maxY + 0.00001, r.minX, .heading(t))) }
        }
        for p in doc.paragraphs {
            let r = rect(p.boundingRegion.boundingBox)
            if insideTable(r) || listBoxes.contains(where: { $0.contains(CGPoint(x: r.midX, y: r.midY)) }) { continue }
            let t = reflow(p.transcript)
            if t.isEmpty || (doc.title.map { reflow($0.transcript) == t } ?? false) { continue }
            items.append((r.maxY, r.minX, .paragraph(t)))
        }
        for tb in doc.tables {
            let r = rect(tb.boundingRegion.boundingBox)
            let nRows = tb.rows.count
            let nCols = tb.columns.count
            guard nRows > 0, nCols > 0 else { continue }
            var grid = Array(repeating: Array(repeating: "", count: nCols), count: nRows)
            for row in tb.rows {
                for c in row {
                    let rr = c.rowRange.lowerBound, cc = c.columnRange.lowerBound
                    guard rr < nRows, cc < nCols, grid[rr][cc].isEmpty else { continue }
                    grid[rr][cc] = reflow(c.content.text.transcript)
                }
            }
            items.append((r.maxY, r.minX, .table(grid)))
        }
        if items.isEmpty { return fromLines(TextRecognizer.lines(in: img)) }
        // Reading order: top to bottom; on the same row, left to right.
        items.sort { abs($0.top - $1.top) > 0.004 ? $0.top > $1.top : $0.left < $1.left }
        return items.map(\.block)
    }

    @available(iOS 26.0, *)
    private static func rect(_ r: NormalizedRect) -> CGRect {
        CGRect(x: r.origin.x, y: r.origin.y, width: r.width, height: r.height)
    }

    /// Lines of a paragraph become one flowing paragraph (hyphenated line ends are joined).
    static func reflow(_ s: String) -> String {
        let lines = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out = ""
        for l in lines {
            if out.isEmpty { out = l }
            else if out.hasSuffix("-") && !out.hasSuffix(" -") { out.removeLast(); out += l }
            else { out += " " + l }
        }
        return out
    }

    /// Fallback: groups text lines into paragraphs by spacing; tall lines become headings.
    static func fromLines(_ lines: [OCRLine]) -> [DocBlock] {
        let sorted = lines.sorted { $0.y + $0.h > $1.y + $1.h }
        guard !sorted.isEmpty else { return [] }
        let heights = sorted.map(\.h).sorted()
        let median = heights[heights.count / 2]
        var blocks = [DocBlock]()
        var cur = [String]()
        var prev: OCRLine?
        func flush() {
            if !cur.isEmpty { blocks.append(.paragraph(reflow(cur.joined(separator: "\n")))); cur = [] }
        }
        for l in sorted {
            if l.h > median * 1.45 {
                flush()
                blocks.append(.heading(l.text))
                prev = nil
                continue
            }
            if let p = prev {
                let gap = p.y - (l.y + l.h)
                if gap > median * 0.9 || abs(l.x - p.x) > 0.08 { flush() }
            }
            cur.append(l.text)
            prev = l
        }
        flush()
        return blocks
    }
}

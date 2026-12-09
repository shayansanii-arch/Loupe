import Foundation

/// Word and Excel files that keep the look of the scanned page: font sizes, bold, alignment,
/// tab columns, lines, tables with merged cells, and pictures where they were.
enum DocxLayoutWriter {
    private static let font = "Arial"

    static func make(_ doc: LDoc, title: String) -> Data {
        let pages = doc.pages.filter { !$0.items.isEmpty }
        let first = pages.first ?? LPage(width: 595, height: 842, left: 56, right: 539, items: [])
        let topMargin = min(72, max(18, (pages.compactMap { $0.items.first?.top }.min() ?? 56) - 2))
        var body = ""
        var media = [(name: String, data: Data)]()
        var pic = 0

        for (pi, page) in pages.enumerated() {
            let left = first.left
            let width = first.right - first.left
            // Pictures float at their place on the page; they hang on the page's first paragraph.
            var anchors = ""
            for it in page.items where it.kind == .image {
                guard let d = it.image else { continue }
                pic += 1
                media.append(("image\(pic).jpeg", d))
                anchors += anchor(it, id: pic, wrap: !it.overText)
            }
            var pendingBreak = pi > 0
            var pendingAnchors = anchors
            var prevBottom = topMargin
            let flow = page.items.filter { $0.kind != .image }
            if flow.isEmpty || flow.first?.kind == .table || !pendingAnchors.isEmpty && flow.first?.kind == .rule {
                body += emptyParagraph(pageBreak: pendingBreak, extra: pendingAnchors)
                pendingBreak = false; pendingAnchors = ""
            }
            for it in flow {
                let gap = max(0, it.top - prevBottom)
                switch it.kind {
                case .text, .list:
                    body += paragraph(it, left: left, width: width, before: gap, pageBreak: pendingBreak, extra: pendingAnchors)
                case .rule:
                    body += ruleParagraph(before: gap, indent: it.x0 - left, right: first.right - it.x1, pageBreak: pendingBreak, extra: pendingAnchors)
                case .table:
                    if let t = it.table { body += table(t, left: left, before: gap) }
                case .image: break
                }
                pendingBreak = false; pendingAnchors = ""
                prevBottom = it.kind == .rule ? it.top : it.bottom
            }
        }
        if body.isEmpty { body = "<w:p/>" }
        let sect = "<w:sectPr><w:pgSz w:w=\"\(tw(first.width))\" w:h=\"\(tw(first.height))\"/><w:pgMar w:top=\"\(tw(topMargin))\" w:right=\"\(tw(max(14, first.width - first.right)))\" w:bottom=\"\(tw(28))\" w:left=\"\(tw(first.left))\" w:header=\"0\" w:footer=\"0\" w:gutter=\"0\"/></w:sectPr>"
        let docXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>\(body)\(sect)</w:body></w:document>
        """
        var rels = "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        for (i, m) in media.enumerated() {
            rels += "<Relationship Id=\"rIdImg\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(m.name)\"/>"
        }
        var z = ZipWriter()
        z.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpeg" ContentType="image/jpeg"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
        """)
        z.add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
        """)
        z.add("docProps/core.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(xmlEscape(title))</dc:title><dc:creator>Loupe</dc:creator></cp:coreProperties>
        """)
        z.add("word/_rels/document.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """)
        z.add("word/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="\(font)" w:hAnsi="\(font)" w:cs="\(font)" w:eastAsia="\(font)"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:before="0" w:after="0" w:line="240" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style></w:styles>
        """)
        z.add("word/document.xml", docXML)
        for m in media { z.add("word/media/\(m.name)", m.data) }
        return z.finish()
    }

    private static func tw(_ pt: Double) -> Int { Int((pt * 20).rounded()) }
    private static func emu(_ pt: Double) -> Int { Int((pt * 12700).rounded()) }

    private static func runs(_ text: String, size: Double, bold: Bool, rtl: Bool) -> String {
        var rpr = bold ? "<w:b/><w:bCs/>" : ""
        rpr += "<w:sz w:val=\"\(Int((size * 2).rounded()))\"/><w:szCs w:val=\"\(Int((size * 2).rounded()))\"/>"
        if rtl { rpr += "<w:rtl/>" }
        var out = ""
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            out += "<w:r><w:rPr>\(rpr)</w:rPr>\(i > 0 ? "<w:br/>" : "")<w:t xml:space=\"preserve\">\(xmlEscape(line))</w:t></w:r>"
        }
        return out
    }

    private static func paragraph(_ p: LItem, left: Double, width: Double, before: Double, pageBreak: Bool, extra: String) -> String {
        let rtl = isRightToLeft(p.text)
        var ppr = pageBreak ? "<w:pageBreakBefore/>" : ""
        if rtl { ppr += "<w:bidi/>" }
        if p.segments.count > 1 {
            ppr += "<w:tabs>"
            for s in p.segments.dropFirst() {
                ppr += "<w:tab w:val=\"\(s.rightAligned ? "right" : "left")\" w:pos=\"\(tw(max(0, s.x - left)))\"/>"
            }
            ppr += "</w:tabs>"
        }
        if p.ruleBelow { ppr += "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"2\" w:color=\"000000\"/></w:pBdr>" }
        ppr += "<w:spacing w:before=\"\(tw(min(before, 72)))\" w:after=\"0\"/>"
        let indent = max(0, p.x0 - left)
        switch p.align {
        case .left: if indent > 2 { ppr += "<w:ind w:left=\"\(tw(indent))\"/>" }; if rtl { ppr += "<w:jc w:val=\"right\"/>" }
        case .center: ppr += "<w:jc w:val=\"center\"/>"
        case .right: ppr += "<w:jc w:val=\"right\"/>"
        }
        var r = ""
        for (i, s) in p.segments.enumerated() {
            let t = i == 0 && p.kind == .list ? "•  " + s.text : s.text
            if i > 0 { r += "<w:r><w:tab/></w:r>" }
            r += runs(t, size: p.size, bold: p.bold && i == 0 || p.bold && p.segments.count == 1, rtl: rtl)
        }
        return "<w:p><w:pPr>\(ppr)</w:pPr>\(extra)\(r)</w:p>"
    }

    private static func emptyParagraph(pageBreak: Bool, extra: String) -> String {
        "<w:p><w:pPr>\(pageBreak ? "<w:pageBreakBefore/>" : "")<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/></w:pPr>\(extra)</w:p>"
    }

    private static func ruleParagraph(before: Double, indent: Double, right: Double, pageBreak: Bool, extra: String) -> String {
        "<w:p><w:pPr>\(pageBreak ? "<w:pageBreakBefore/>" : "")<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"000000\"/></w:pBdr><w:spacing w:before=\"\(tw(min(before, 72)))\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/><w:ind w:left=\"\(tw(max(0, indent)))\" w:right=\"\(tw(max(0, right)))\"/></w:pPr>\(extra)</w:p>"
    }

    private static func anchor(_ it: LItem, id: Int, wrap: Bool) -> String {
        let w = emu(it.x1 - it.x0), h = emu(it.bottom - it.top)
        return """
        <w:r><w:drawing><wp:anchor distT="0" distB="0" distL="\(wrap ? 114300 : 0)" distR="\(wrap ? 114300 : 0)" simplePos="0" relativeHeight="\(251_658_240 + id)" behindDoc="0" locked="0" layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="page"><wp:posOffset>\(emu(it.x0))</wp:posOffset></wp:positionH><wp:positionV relativeFrom="page"><wp:posOffset>\(emu(it.top))</wp:posOffset></wp:positionV><wp:extent cx="\(w)" cy="\(h)"/><wp:effectExtent l="0" t="0" r="0" b="0"/>\(wrap ? "<wp:wrapSquare wrapText=\"bothSides\"/>" : "<wp:wrapNone/>")<wp:docPr id="\(id)" name="Picture \(id)"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(id)" name="image\(id).jpeg"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(w)" cy="\(h)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>
        """
    }

    private static func table(_ t: LTable, left: Double, before: Double) -> String {
        let border = #"w:val="single" w:sz="4" w:space="0" w:color="000000""#
        let widths = (0..<t.cols).map { tw(t.colX[$0 + 1] - t.colX[$0]) }
        var x = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblInd w:w=\"\(tw(max(0, t.colX[0] - left)))\" w:type=\"dxa\"/><w:tblBorders><w:top \(border)/><w:left \(border)/><w:bottom \(border)/><w:right \(border)/><w:insideH \(border)/><w:insideV \(border)/></w:tblBorders><w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:left w:w=\"80\" w:type=\"dxa\"/><w:right w:w=\"80\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
        x += widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        x += "</w:tblGrid>"
        // Which cell starts where, and which grid places are covered by a merged cell.
        var start = [String: LCell]()
        var coveredBy = [String: LCell]()
        for c in t.cells {
            start["\(c.r),\(c.c)"] = c
            for r in c.r..<(c.r + c.rs) { for k in c.c..<(c.c + c.cs) where !(r == c.r && k == c.c) { coveredBy["\(r),\(k)"] = c } }
        }
        for r in 0..<t.rows {
            x += "<w:tr><w:trPr><w:trHeight w:val=\"\(tw(t.rowY[r + 1] - t.rowY[r]))\"/></w:trPr>"
            var c = 0
            while c < t.cols {
                if let cell = start["\(r),\(c)"] {
                    let w = widths[c..<min(t.cols, c + cell.cs)].reduce(0, +)
                    var tcpr = "<w:tcW w:w=\"\(w)\" w:type=\"dxa\"/>"
                    if cell.cs > 1 { tcpr += "<w:gridSpan w:val=\"\(cell.cs)\"/>" }
                    if cell.rs > 1 { tcpr += "<w:vMerge w:val=\"restart\"/>" }
                    let rtl = isRightToLeft(cell.text)
                    x += "<w:tc><w:tcPr>\(tcpr)</w:tcPr><w:p><w:pPr>\(rtl ? "<w:bidi/><w:jc w:val=\"right\"/>" : "")</w:pPr>\(runs(cell.text, size: cell.size, bold: cell.bold, rtl: rtl))</w:p></w:tc>"
                    c += max(1, cell.cs)
                } else if let cell = coveredBy["\(r),\(c)"], cell.r < r, cell.c == c {
                    let w = widths[c..<min(t.cols, c + cell.cs)].reduce(0, +)
                    x += "<w:tc><w:tcPr><w:tcW w:w=\"\(w)\" w:type=\"dxa\"/>\(cell.cs > 1 ? "<w:gridSpan w:val=\"\(cell.cs)\"/>" : "")<w:vMerge/></w:tcPr><w:p/></w:tc>"
                    c += max(1, cell.cs)
                } else {
                    x += "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[c])\" w:type=\"dxa\"/></w:tcPr><w:p/></w:tc>"
                    c += 1
                }
            }
            x += "</w:tr>"
        }
        // Space before the table: an empty spacer paragraph of that height.
        let spacer = before > 2 ? "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"\(tw(min(before, 72)))\" w:lineRule=\"exact\"/></w:pPr></w:p>" : ""
        return spacer + x + "</w:tbl>"
    }
}

// MARK: - Excel

struct LSheet: Codable, Sendable {
    var name: String
    var table: LTable
    var bordered: Bool
    /// Pictures: frame in points relative to the sheet's top-left cell.
    var pictures: [LPicture]
}

struct LPicture: Codable, Sendable {
    var frame: CGRect
    var data: Data
}

enum XlsxLayoutWriter {
    /// Tables keep their column widths, row heights and merged cells. A page with no table becomes
    /// a sheet with one row per line of text and columns where the text has columns.
    static func sheets(_ doc: LDoc) -> [LSheet] {
        var out = [LSheet]()
        let hasTables = !doc.tables.isEmpty
        for (pi, page) in doc.pages.enumerated() {
            if hasTables {
                for it in page.items where it.kind == .table {
                    guard let t = it.table else { continue }
                    let box = CGRect(x: it.x0, y: it.top, width: it.x1 - it.x0, height: it.bottom - it.top)
                    let pics = page.items.filter { $0.kind == .image && $0.image != nil }
                        .map { CGRect(x: $0.x0, y: $0.top, width: $0.x1 - $0.x0, height: $0.bottom - $0.top) }
                        .enumerated().filter { box.intersects($0.element) }
                    let images = page.items.filter { $0.kind == .image }
                    out.append(LSheet(name: "Table \(out.count + 1)", table: t, bordered: true,
                                           pictures: pics.map { (i, r) in LPicture(frame: r.offsetBy(dx: -t.colX[0], dy: -t.rowY[0]), data: images[i].image!) }))
                }
            } else if let s = textSheet(page, name: "Page \(pi + 1)") {
                out.append(s)
            }
        }
        return out
    }

    private static func textSheet(_ page: LPage, name: String) -> LSheet? {
        let paras = page.items.filter { $0.kind == .text || $0.kind == .list }
        guard !paras.isEmpty else { return nil }
        // Column starts: the left edge plus every tab position (close ones merged).
        var starts = [page.left]
        for p in paras { for s in p.segments.dropFirst() where !s.rightAligned { starts.append(s.x) } }
        starts.sort()
        var cols = [Double]()
        for x in starts where cols.last.map({ x - $0 > 30 }) ?? true { cols.append(x) }
        let hasRight = paras.contains { $0.segments.last?.rightAligned == true && $0.segments.count > 1 }
        var colX = cols + [page.right]
        if hasRight, let last = colX.last, let prev = colX.dropLast().last, last - prev > 140 { colX.insert(last - 110, at: colX.count - 1) }
        var rowY = [Double]()
        var cells = [LCell]()
        let top = paras[0].top - 2
        for (r, p) in paras.enumerated() {
            rowY.append(r == 0 ? top : (paras[r - 1].bottom + p.top) / 2)
            for (k, s) in p.segments.enumerated() {
                var c: Int
                if s.rightAligned && k > 0 { c = colX.count - 2 }
                else { c = max(0, (colX.lastIndex { $0 <= s.x + 6 } ?? 0)); c = min(c, colX.count - 2) }
                let text = k == 0 && p.kind == .list ? "• " + s.text : s.text
                if let i = cells.firstIndex(where: { $0.r == r && $0.c == c }) { cells[i].text += " " + text; continue }
                var cell = LCell(r: r, c: c, rs: 1, cs: 1, text: text, size: p.size, bold: p.bold)
                cell.right = s.rightAligned || p.align == .right
                cells.append(cell)
            }
        }
        rowY.append(paras.last!.bottom + 2)
        // A piece of text runs on into empty columns to its right.
        for i in cells.indices {
            let c = cells[i]
            var end = c.c + 1
            while end < colX.count - 1 && !cells.contains(where: { $0.r == c.r && $0.c == end }) { end += 1 }
            cells[i].cs = end - c.c
        }
        for i in rowY.indices.dropFirst() where rowY[i] <= rowY[i - 1] + 6 { rowY[i] = rowY[i - 1] + 6 }
        let t = LTable(colX: colX, rowY: rowY, cells: cells)
        let pics = page.items.filter { $0.kind == .image }.compactMap { it -> LPicture? in
            guard let d = it.image else { return nil }
            return LPicture(frame: CGRect(x: it.x0 - colX[0], y: it.top - rowY[0], width: it.x1 - it.x0, height: it.bottom - it.top), data: d)
        }
        return LSheet(name: name, table: t, bordered: false, pictures: pics)
    }

    static func make(_ sheets: [LSheet]) -> Data {
        let list = sheets.isEmpty ? [LSheet(name: "Sheet1", table: LTable(colX: [0, 64], rowY: [0, 15], cells: []), bordered: false, pictures: [])] : sheets
        // Styles: one font per size/bold, one format per font/alignment/border.
        var fonts = ["<font><sz val=\"11\"/><name val=\"Arial\"/></font>"]
        var fontIndex = [String: Int]()
        var xfs = ["<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"]
        var xfIndex = [String: Int]()
        func style(_ c: LCell, bordered: Bool) -> Int {
            let fk = "\(c.size)-\(c.bold)"
            let f = fontIndex[fk] ?? {
                fonts.append("<font>\(c.bold ? "<b/>" : "")<sz val=\"\(c.size)\"/><name val=\"Arial\"/></font>")
                fontIndex[fk] = fonts.count - 1
                return fonts.count - 1
            }()
            let right = c.right == true || isRightToLeft(c.text)
            let key = "\(f)-\(right)-\(bordered)"
            if let x = xfIndex[key] { return x }
            xfs.append("<xf numFmtId=\"0\" fontId=\"\(f)\" fillId=\"0\" borderId=\"\(bordered ? 1 : 0)\" xfId=\"0\" applyFont=\"1\" applyBorder=\"1\" applyAlignment=\"1\"><alignment horizontal=\"\(right ? "right" : "left")\" vertical=\"top\" wrapText=\"1\"\(isRightToLeft(c.text) ? " readingOrder=\"2\"" : "")/></xf>")
            xfIndex[key] = xfs.count - 1
            return xfs.count - 1
        }
        var z = ZipWriter()
        var overrides = "", wbSheets = "", rels = "", imageNo = 0
        var sheetXML = [String]()
        for (i, s) in list.enumerated() {
            overrides += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            wbSheets += "<sheet name=\"\(xmlEscape(sheetName(s.name, i)))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
            let t = s.table
            var cols = "<cols>"
            for c in 0..<t.cols {
                let pt = t.colX[c + 1] - t.colX[c]
                cols += "<col min=\"\(c + 1)\" max=\"\(c + 1)\" width=\"\(String(format: "%.2f", max(1, (pt / 0.75 - 5) / 7)))\" customWidth=\"1\"/>"
            }
            cols += "</cols>"
            var rows = ""
            var merges = [String]()
            for r in 0..<t.rows {
                rows += "<row r=\"\(r + 1)\" ht=\"\(String(format: "%.1f", t.rowY[r + 1] - t.rowY[r]))\" customHeight=\"1\">"
                for cell in t.cells.filter({ $0.r == r }).sorted(by: { $0.c < $1.c }) {
                    let ref = "\(XlsxWriter.column(cell.c))\(r + 1)"
                    let st = style(cell, bordered: s.bordered)
                    let num = cell.text.replacingOccurrences(of: ",", with: "")
                    if Double(num) != nil, num.count < 16, !num.hasPrefix("0") || num == "0" || num.hasPrefix("0.") {
                        rows += "<c r=\"\(ref)\" s=\"\(st)\"><v>\(num)</v></c>"
                    } else {
                        rows += "<c r=\"\(ref)\" s=\"\(st)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(cell.text))</t></is></c>"
                    }
                    if cell.rs > 1 || cell.cs > 1 {
                        merges.append("\(ref):\(XlsxWriter.column(cell.c + cell.cs - 1))\(cell.r + cell.rs)")
                    }
                }
                rows += "</row>"
            }
            var x = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheetViews><sheetView workbookViewId=\"0\" showGridLines=\"\(s.bordered ? 1 : 0)\"/></sheetViews>\(cols)<sheetData>\(rows)</sheetData>"
            if !merges.isEmpty { x += "<mergeCells count=\"\(merges.count)\">" + merges.map { "<mergeCell ref=\"\($0)\"/>" }.joined() + "</mergeCells>" }
            if !s.pictures.isEmpty {
                x += "<drawing r:id=\"rId1\"/>"
                z.add("xl/worksheets/_rels/sheet\(i + 1).xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/drawing\" Target=\"../drawings/drawing\(i + 1).xml\"/></Relationships>")
                overrides += "<Override PartName=\"/xl/drawings/drawing\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.drawing+xml\"/>"
                var d = "", drels = ""
                for (k, p) in s.pictures.enumerated() {
                    imageNo += 1
                    z.add("xl/media/image\(imageNo).jpeg", p.data)
                    drels += "<Relationship Id=\"rId\(k + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"../media/image\(imageNo).jpeg\"/>"
                    let e = { (v: Double) in Int((v * 12700).rounded()) }
                    d += "<xdr:absoluteAnchor><xdr:pos x=\"\(e(max(0, p.frame.minX)))\" y=\"\(e(max(0, p.frame.minY)))\"/><xdr:ext cx=\"\(e(p.frame.width))\" cy=\"\(e(p.frame.height))\"/><xdr:pic><xdr:nvPicPr><xdr:cNvPr id=\"\(k + 2)\" name=\"Picture \(k + 1)\"/><xdr:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></xdr:cNvPicPr></xdr:nvPicPr><xdr:blipFill><a:blip r:embed=\"rId\(k + 1)\"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill><xdr:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(e(p.frame.width))\" cy=\"\(e(p.frame.height))\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></xdr:spPr></xdr:pic><xdr:clientData/></xdr:absoluteAnchor>"
                }
                z.add("xl/drawings/drawing\(i + 1).xml", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><xdr:wsDr xmlns:xdr=\"http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">\(d)</xdr:wsDr>")
                z.add("xl/drawings/_rels/drawing\(i + 1).xml.rels", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(drels)</Relationships>")
            }
            x += "</worksheet>"
            sheetXML.append(x)
        }
        for (i, x) in sheetXML.enumerated() { z.add("xl/worksheets/sheet\(i + 1).xml", x) }
        rels += "<Relationship Id=\"rId\(list.count + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        z.add("xl/styles.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><fonts count=\"\(fonts.count)\">\(fonts.joined())</fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"2\"><border><left/><right/><top/><bottom/><diagonal/></border><border><left style=\"thin\"><color rgb=\"FF000000\"/></left><right style=\"thin\"><color rgb=\"FF000000\"/></right><top style=\"thin\"><color rgb=\"FF000000\"/></top><bottom style=\"thin\"><color rgb=\"FF000000\"/></bottom><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"\(xfs.count)\">\(xfs.joined())</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>")
        z.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpeg" ContentType="image/jpeg"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\(overrides)</Types>
        """)
        z.add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        z.add("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(wbSheets)</sheets></workbook>
        """)
        z.add("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """)
        return z.finish()
    }

    private static func sheetName(_ n: String, _ i: Int) -> String {
        let bad = CharacterSet(charactersIn: "[]:*?/\\")
        let s = n.components(separatedBy: bad).joined()
        return String((s.isEmpty ? "Sheet\(i + 1)" : s).prefix(31))
    }
}

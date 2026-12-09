import Foundation

/// A piece of a recognized document, in reading order.
enum DocBlock: Hashable, Sendable, Codable {
    case heading(String)
    case paragraph(String)
    case listItem(String)
    case table([[String]])
    case pageBreak

    var plainText: String {
        switch self {
        case .heading(let t), .paragraph(let t): return t
        case .listItem(let t): return "• " + t
        case .table(let rows): return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        case .pageBreak: return ""
        }
    }
}

extension Array where Element == DocBlock {
    var plainText: String {
        map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    var tables: [[[String]]] {
        compactMap { if case .table(let t) = $0 { return t } else { return nil } }
    }
}

// MARK: - Minimal ZIP (stored, no compression): enough for .docx and .xlsx

struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    mutating func add(_ path: String, _ content: Data) {
        let name = Data(path.utf8)
        let crc = Self.crc32(content)
        let size = UInt32(content.count)
        let offset = UInt32(body.count)
        // Local file header
        var h = Self.le32(0x0403_4B50)
        h += Self.le16(20); h += Self.le16(0x0800); h += Self.le16(0)      // version, flags (UTF-8 names), stored
        h += Self.le16(0); h += Self.le16(0x21)                             // time, date (1980-01-01)
        h += Self.le32(crc); h += Self.le32(size); h += Self.le32(size)
        h += Self.le16(UInt16(name.count)); h += Self.le16(0)
        body += h + name + content
        // Central directory entry
        var c = Self.le32(0x0201_4B50)
        c += Self.le16(20); c += Self.le16(20); c += Self.le16(0x0800); c += Self.le16(0)
        c += Self.le16(0); c += Self.le16(0x21)
        c += Self.le32(crc); c += Self.le32(size); c += Self.le32(size)
        c += Self.le16(UInt16(name.count)); c += Self.le16(0); c += Self.le16(0)
        c += Self.le16(0); c += Self.le16(0); c += Self.le32(0); c += Self.le32(offset)
        directory += c + name
        count += 1
    }

    mutating func add(_ path: String, _ text: String) { add(path, Data(text.utf8)) }

    func finish() -> Data {
        var end = Self.le32(0x0605_4B50)
        end += Self.le16(0); end += Self.le16(0)
        end += Self.le16(count); end += Self.le16(count)
        end += Self.le32(UInt32(directory.count)); end += Self.le32(UInt32(body.count))
        end += Self.le16(0)
        return body + directory + end
    }
}

func xmlEscape(_ s: String) -> String {
    var out = ""
    for ch in s.unicodeScalars {
        switch ch {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        default:
            // Drop control characters XML does not allow.
            if ch.value < 0x20 && ch != "\t" && ch != "\n" && ch != "\r" { continue }
            out.unicodeScalars.append(ch)
        }
    }
    return out
}

/// Right-to-left text (Persian, Arabic, Hebrew) by its first strong character.
func isRightToLeft(_ s: String) -> Bool {
    for u in s.unicodeScalars {
        switch u.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: return false
        default: continue
        }
    }
    return false
}

// MARK: - Word (.docx)

enum DocxWriter {
    static func make(_ blocks: [DocBlock], title: String) -> Data {
        var body = ""
        for b in blocks {
            switch b {
            case .heading(let t): body += paragraph(t, style: "Heading1")
            case .paragraph(let t): body += paragraph(t, style: nil)
            case .listItem(let t): body += paragraph("• " + t, style: "ListParagraph")
            case .table(let rows): body += table(rows)
            case .pageBreak: body += #"<w:p><w:r><w:br w:type="page"/></w:r></w:p>"#
            }
        }
        let doc = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        var z = ZipWriter()
        z.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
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
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """)
        z.add("word/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Arial"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:bCs/><w:sz w:val="32"/><w:szCs w:val="32"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="360"/><w:spacing w:after="60"/></w:pPr></w:style></w:styles>
        """)
        z.add("word/document.xml", doc)
        return z.finish()
    }

    private static func run(_ t: String, rtl: Bool) -> String {
        "<w:r>\(rtl ? "<w:rPr><w:rtl/></w:rPr>" : "")<w:t xml:space=\"preserve\">\(xmlEscape(t))</w:t></w:r>"
    }

    private static func paragraph(_ t: String, style: String?) -> String {
        let rtl = isRightToLeft(t)
        var ppr = ""
        if let style { ppr += "<w:pStyle w:val=\"\(style)\"/>" }
        if rtl { ppr += "<w:bidi/><w:jc w:val=\"right\"/>" }
        return "<w:p>\(ppr.isEmpty ? "" : "<w:pPr>\(ppr)</w:pPr>")\(run(t, rtl: rtl))</w:p>"
    }

    private static func table(_ rows: [[String]]) -> String {
        let cols = rows.map(\.count).max() ?? 0
        guard cols > 0 else { return "" }
        let rtl = rows.flatMap { $0 }.contains { isRightToLeft($0) }
        let w = 9638 / cols
        let border = #"w:val="single" w:sz="4" w:space="0" w:color="999999""#
        var x = "<w:tbl><w:tblPr>\(rtl ? "<w:bidiVisual/>" : "")<w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders><w:top \(border)/><w:left \(border)/><w:bottom \(border)/><w:right \(border)/><w:insideH \(border)/><w:insideV \(border)/></w:tblBorders></w:tblPr><w:tblGrid>"
        x += String(repeating: "<w:gridCol w:w=\"\(w)\"/>", count: cols)
        x += "</w:tblGrid>"
        for r in rows {
            x += "<w:tr>"
            for c in 0..<cols {
                let t = c < r.count ? r[c] : ""
                x += "<w:tc><w:tcPr><w:tcW w:w=\"\(w)\" w:type=\"dxa\"/></w:tcPr>\(paragraph(t, style: nil))</w:tc>"
            }
            x += "</w:tr>"
        }
        return x + "</w:tbl><w:p/>"
    }
}

// MARK: - Excel (.xlsx)

enum XlsxWriter {
    /// One sheet per table. Numbers are stored as numbers.
    static func make(_ sheets: [(name: String, rows: [[String]])]) -> Data {
        let list = sheets.isEmpty ? [("Sheet1", [[String]]())] : sheets
        var z = ZipWriter()
        var overrides = ""
        var wbSheets = ""
        var rels = ""
        for (i, _) in list.enumerated() {
            overrides += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            wbSheets += "<sheet name=\"\(xmlEscape(sheetName(list[i].0, i)))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
        }
        z.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\(overrides)</Types>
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
        for (i, s) in list.enumerated() { z.add("xl/worksheets/sheet\(i + 1).xml", sheet(s.1)) }
        return z.finish()
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { r in
            r.map { c in c.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + c.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : c }
                .joined(separator: ",")
        }.joined(separator: "\n")
    }

    private static func sheetName(_ n: String, _ i: Int) -> String {
        let bad = CharacterSet(charactersIn: "[]:*?/\\")
        let s = n.components(separatedBy: bad).joined()
        return String((s.isEmpty ? "Sheet\(i + 1)" : s).prefix(31))
    }

    static func column(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
        return s
    }

    private static func sheet(_ rows: [[String]]) -> String {
        var x = ""
        for (ri, r) in rows.enumerated() {
            x += "<row r=\"\(ri + 1)\">"
            for (ci, v) in r.enumerated() where !v.isEmpty {
                let ref = "\(column(ci))\(ri + 1)"
                let num = v.replacingOccurrences(of: ",", with: "")
                if Double(num) != nil, num.count < 16, !num.hasPrefix("0") || num == "0" || num.hasPrefix("0.") {
                    x += "<c r=\"\(ref)\"><v>\(num)</v></c>"
                } else {
                    x += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(v))</t></is></c>"
                }
            }
            x += "</row>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(x)</sheetData></worksheet>
        """
    }
}

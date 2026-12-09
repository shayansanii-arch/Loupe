#if DEBUG
import UIKit

/// Test pages with a real layout (a CV with a photo, a form with a table and a stamp),
/// used by UI tests with `-sampleDocs` to check To Word and To Excel.
enum SampleDocs {
    static let size = CGSize(width: 1240, height: 1754)   // A4 at 150 dpi

    static func page(_ i: Int) -> UIImage { i == 1 ? cv() : form() }

    private static func fmt() -> UIGraphicsImageRendererFormat { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }
    private static func font(_ pt: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
        // Sizes are given in points of the A4 page (595 pt wide).
        let px = pt * 1240 / 595
        var f = bold ? UIFont.boldSystemFont(ofSize: px) : UIFont.systemFont(ofSize: px)
        if italic, let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) { f = UIFont(descriptor: d, size: px) }
        return f
    }
    private static func draw(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: UIFont, right: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
        let w = (s as NSString).size(withAttributes: a).width
        (s as NSString).draw(at: CGPoint(x: right ? x - w : x, y: y), withAttributes: a)
    }
    private static func para(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ f: UIFont) -> CGFloat {
        let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
        let r = (s as NSString).boundingRect(with: CGSize(width: w, height: 2000), options: .usesLineFragmentOrigin, attributes: a, context: nil)
        (s as NSString).draw(with: CGRect(x: x, y: y, width: w, height: r.height), options: .usesLineFragmentOrigin, attributes: a, context: nil)
        return y + r.height
    }
    private static func rule(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat) {
        let p = UIBezierPath(); p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: x1, y: y)); p.lineWidth = 2.5
        UIColor.black.setStroke(); p.stroke()
    }

    /// A photo of a blue-ink signature on slightly shaded paper.
    static func signaturePhoto() -> Data? {
        let sz = CGSize(width: 900, height: 600)
        return UIGraphicsImageRenderer(size: sz, format: fmt()).image { ctx in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor(white: 0.95, alpha: 1).cgColor, UIColor(white: 0.8, alpha: 1).cgColor] as CFArray,
                               locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: sz.width, y: sz.height), options: [])
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 150, y: 380))
            p.addCurve(to: CGPoint(x: 330, y: 240), controlPoint1: CGPoint(x: 200, y: 150), controlPoint2: CGPoint(x: 260, y: 420))
            p.addCurve(to: CGPoint(x: 520, y: 330), controlPoint1: CGPoint(x: 400, y: 120), controlPoint2: CGPoint(x: 450, y: 420))
            p.addCurve(to: CGPoint(x: 760, y: 260), controlPoint1: CGPoint(x: 600, y: 230), controlPoint2: CGPoint(x: 680, y: 360))
            p.lineWidth = 9; p.lineCapStyle = .round
            UIColor(red: 0.1, green: 0.15, blue: 0.55, alpha: 1).setStroke(); p.stroke()
        }.jpegData(compressionQuality: 0.9)
    }

    static func cv() -> UIImage {
        UIGraphicsImageRenderer(size: size, format: fmt()).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let L: CGFloat = 120, R: CGFloat = 1120
            // Photo, top right: a person-like shape on blue.
            let photo = CGRect(x: 900, y: 110, width: 220, height: 280)
            UIColor(red: 0.12, green: 0.2, blue: 0.38, alpha: 1).setFill(); ctx.fill(photo)
            UIColor(red: 0.86, green: 0.7, blue: 0.6, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 960, y: 150, width: 100, height: 130)).fill()
            UIColor(red: 0.4, green: 0.4, blue: 0.45, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 925, y: 290, width: 170, height: 100), cornerRadius: 50).fill()

            draw("Alex Morgan", L, 140, font(20, bold: true))
            draw("Project Assistant | Operations", L, 200, font(12, bold: true))
            draw("Berlin, Germany | +49 30 1234567", L, 250, font(10))
            draw("alex.morgan@example.com", L, 285, font(10))
            var y: CGFloat = 430
            draw("PROFESSIONAL SUMMARY", L, y, font(11, bold: true)); rule(y + 36, L, R)
            y = para("Project assistant with four years of experience in project documentation, tender preparation and records management. Good with spreadsheets and planning tools.", L, y + 56, R - L, font(10))
            y += 50
            draw("EDUCATION", L, y, font(11, bold: true)); rule(y + 36, L, R)
            y += 64
            draw("MBA in International Business", L, y, font(10, bold: true)); draw("03/2024 - 09/2026", R, y, font(10), right: true)
            y += 38
            draw("University of Applied Sciences, Berlin", L, y, font(10, italic: true))
            y += 44
            draw("•  Final grade: 2.0 (good)", L + 10, y, font(10)); y += 36
            draw("•  Thesis on data governance and reporting", L + 10, y, font(10)); y += 60
            draw("B.Sc. in Architecture", L, y, font(10, bold: true)); draw("09/2015 - 01/2020", R, y, font(10), right: true)
            y += 70
            draw("EXPERIENCE", L, y, font(11, bold: true)); rule(y + 36, L, R)
            y += 64
            draw("Project Assistant, Example GmbH", L, y, font(10, bold: true)); draw("2021 - 2024", R, y, font(10), right: true)
            y += 40
            _ = para("Prepared tender documents, kept the project archive in order and coordinated deadlines with the project team and clients.", L, y, R - L, font(10))
        }
    }

    static func form() -> UIImage {
        UIGraphicsImageRenderer(size: size, format: fmt()).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let x0: CGFloat = 100, x1: CGFloat = 1140
            let cols: [CGFloat] = [x0, 420, 760, x1]
            let rows: [CGFloat] = [160, 330, 430, 530, 620, 710]
            UIColor.black.setStroke()
            func line(_ a: CGPoint, _ b: CGPoint) { let p = UIBezierPath(); p.move(to: a); p.addLine(to: b); p.lineWidth = 2; p.stroke() }
            for y in rows { line(CGPoint(x: x0, y: y), CGPoint(x: x1, y: y)) }
            line(CGPoint(x: x0, y: rows[0]), CGPoint(x: x0, y: rows.last!)); line(CGPoint(x: x1, y: rows[0]), CGPoint(x: x1, y: rows.last!))
            // Row 1: wide first cell (merged over two columns).
            line(CGPoint(x: cols[2], y: rows[0]), CGPoint(x: cols[2], y: rows[1]))
            for r in 1..<5 { for c in [cols[1], cols[2]] { line(CGPoint(x: c, y: rows[r]), CGPoint(x: c, y: rows[r + 1])) } }
            draw("Registration Certificate", x0 + 20, rows[0] + 30, font(16, bold: true))
            draw("Office copy", cols[2] + 20, rows[0] + 30, font(9))
            let data = [["Name", "City", "Date"], ["Morgan", "Berlin", "24.06.2025"], ["Lee", "Hamburg", "01.05.2025"], ["Novak", "Munich", "12.03.2025"]]
            for (r, row) in data.enumerated() {
                for (c, t) in row.enumerated() { draw(t, cols[c] + 20, rows[r + 1] + 28, font(10, bold: r == 0)) }
            }
            draw("Berlin, 24.06.2025", x0, 800, font(10))
            // A blue round stamp over the signature line.
            let st = CGRect(x: 560, y: 760, width: 220, height: 220)
            UIColor(red: 0.2, green: 0.3, blue: 0.75, alpha: 0.85).setStroke()
            let o = UIBezierPath(ovalIn: st); o.lineWidth = 6; o.stroke()
            let i = UIBezierPath(ovalIn: st.insetBy(dx: 30, dy: 30)); i.lineWidth = 3; i.stroke()
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 28), .foregroundColor: UIColor(red: 0.2, green: 0.3, blue: 0.75, alpha: 0.85)]
            ("CITY OFFICE" as NSString).draw(at: CGPoint(x: st.minX + 30, y: st.midY - 18), withAttributes: a)
        }
    }
}
#endif

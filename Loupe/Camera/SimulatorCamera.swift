import UIKit

/// Stand-in for the camera on the Simulator (which has none): a photo of a sample page lying
/// slightly skewed on a dark desk, so the whole scan flow can be run and tested.
enum SimulatorCamera {
    static var counter = 0

    static func photo() -> Data? {
        counter += 1
        let size = CGSize(width: 1512, height: 2016)
        let page = samplePage(number: counter)
        let img = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor(white: 0.18, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let c = ctx.cgContext
            c.translateBy(x: size.width / 2, y: size.height / 2)
            c.rotate(by: 0.06)
            let w = size.width * 0.72, h = w * 1.414
            page.draw(in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        }
        return img.jpegData(compressionQuality: 0.92)
    }

    static func samplePage(number: Int, size: CGSize = CGSize(width: 1240, height: 1754)) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            UIColor(red: 0.96, green: 0.94, blue: 0.88, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let k = size.width / 1240
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 64 * k), .foregroundColor: UIColor.black]
            "Loupe sample page \(number)".draw(at: CGPoint(x: 90 * k, y: 90 * k), withAttributes: title)
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 34 * k), .foregroundColor: UIColor.darkGray]
            let para = "The quick brown fox jumps over the lazy dog. Scanning test text for Loupe. "
            let rows = number == 3 ? 6 : 16   // page 3 also has a table (for To Excel)
            String(repeating: para, count: rows).draw(in: CGRect(x: 90 * k, y: 220 * k, width: size.width - 180 * k, height: size.height - 320 * k),
                                                      withAttributes: body)
            if number == 3 {
                let cells = [["Item", "Qty", "Price"], ["Paper", "2", "4.50"], ["Ink", "1", "12.00"], ["Folder", "3", "7.25"]]
                let x0 = 90 * k, y0 = 900 * k, cw = (size.width - 180 * k) / 3, ch = 90 * k
                let cell: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 36 * k), .foregroundColor: UIColor.black]
                UIColor.black.setStroke()
                for (r, row) in cells.enumerated() {
                    for (c, t) in row.enumerated() {
                        let rect = CGRect(x: x0 + CGFloat(c) * cw, y: y0 + CGFloat(r) * ch, width: cw, height: ch)
                        let path = UIBezierPath(rect: rect); path.lineWidth = 2 * k; path.stroke()
                        t.draw(at: CGPoint(x: rect.minX + 16 * k, y: rect.minY + 22 * k), withAttributes: cell)
                    }
                }
            }
        }
    }
}

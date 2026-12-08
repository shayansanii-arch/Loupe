#if DEBUG
import SwiftUI
import UIKit

/// Simulator-only: `-demoEdit` opens the editor on a synthetic shadowed page (no camera needed).
enum DebugDemo {
    static func page() -> CGImage? {
        let size = CGSize(width: 1240, height: 1754)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.93, green: 0.90, blue: 0.82, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let para = "Loupe test page · سلام، این یک صفحه آزمایشی است. The quick brown fox jumps over the lazy dog. "
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.darkGray]
            String(repeating: para, count: 30).draw(in: CGRect(x: 90, y: 110, width: 1060, height: 1500), withAttributes: attrs)
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 90, y: 1600, width: 300, height: 60))
            // Shadow of a phone/hand over the corner.
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor.black.withAlphaComponent(0.45).cgColor, UIColor.clear.cgColor] as CFArray,
                               locations: [0, 1])!
            ctx.cgContext.drawRadialGradient(g, startCenter: CGPoint(x: 1150, y: 1650), startRadius: 0,
                                             endCenter: CGPoint(x: 1150, y: 1650), endRadius: 900, options: [])
        }
        return img.cgImage
    }
}
#endif

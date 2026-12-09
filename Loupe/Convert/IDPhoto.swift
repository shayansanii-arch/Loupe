import UIKit
import CoreImage
import Vision

struct IDPhotoSpec: Hashable, Identifiable {
    var name: String
    var widthMM: Double
    var heightMM: Double
    var headMM: Double        // chin to top of head
    var topMM: Double         // top of the photo to top of the head
    var id: String { name }

    static let all: [IDPhotoSpec] = [
        IDPhotoSpec(name: "Passport · EU / Schengen 35×45 mm", widthMM: 35, heightMM: 45, headMM: 34, topMM: 4.5),
        IDPhotoSpec(name: "Iran 3×4 cm", widthMM: 30, heightMM: 40, headMM: 26, topMM: 5),
        IDPhotoSpec(name: "US 2×2 in", widthMM: 50.8, heightMM: 50.8, headMM: 30, topMM: 8),
        IDPhotoSpec(name: "UK 35×45 mm", widthMM: 35, heightMM: 45, headMM: 32, topMM: 5),
        IDPhotoSpec(name: "Canada 50×70 mm", widthMM: 50, heightMM: 70, headMM: 34, topMM: 14),
        IDPhotoSpec(name: "China 33×48 mm", widthMM: 33, heightMM: 48, headMM: 30, topMM: 5),
        IDPhotoSpec(name: "India 2×2 in", widthMM: 50.8, heightMM: 50.8, headMM: 30, topMM: 8),
    ]

    var short: String { name.components(separatedBy: " · ").last ?? name }
}

enum IDBackground: String, CaseIterable, Identifiable {
    case white = "White", gray = "Light Gray", blue = "Blue", original = "Original"
    var id: String { rawValue }
    var color: UIColor? {
        switch self {
        case .white: return .white
        case .gray: return UIColor(white: 0.9, alpha: 1)
        case .blue: return UIColor(red: 0.26, green: 0.56, blue: 0.86, alpha: 1)
        case .original: return nil
        }
    }
}

/// A portrait prepared once (person cut out, face found); crops are made from it on demand.
struct IDPortrait {
    let photo: CIImage          // upright, origin at 0,0
    let mask: CIImage?          // person mask, same size (nil if no person was found)
    let chinY: CGFloat?         // pixel rows, origin top-left
    let crownY: CGFloat?
    let centerX: CGFloat?

    var size: CGSize { photo.extent.size }
    var faceFound: Bool { chinY != nil }

    static func prepare(_ image: UIImage) -> IDPortrait? {
        // Draw once so the pixels are upright whatever the photo's orientation flag says.
        guard let cg = render(image) else { return nil }
        let photo = CIImage(cgImage: cg)
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        let seg = VNGeneratePersonSegmentationRequest()
        seg.qualityLevel = .accurate
        seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let faces = VNDetectFaceRectanglesRequest()
        try? handler.perform([seg, faces])

        var mask: CIImage?
        if let pb = seg.results?.first?.pixelBuffer {
            let m = CIImage(cvPixelBuffer: pb)
            mask = m.transformed(by: CGAffineTransform(scaleX: w / m.extent.width, y: h / m.extent.height))
                .applyingGaussianBlur(sigma: max(1, w / 900)).cropped(to: photo.extent)
        }
        guard let face = (faces.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width }) else {
            return IDPortrait(photo: photo, mask: mask, chinY: nil, crownY: nil, centerX: nil)
        }
        let fb = face.boundingBox   // normalized, origin bottom-left
        let chin = (1 - fb.minY) * h
        let faceTop = (1 - fb.maxY) * h
        // Top of the head: the highest point of the person mask above the face; else estimated.
        var crown = faceTop - fb.height * h * 0.45
        if let mask, let top = topOfMask(mask, x0: fb.minX * w, x1: fb.maxX * w, above: faceTop, size: CGSize(width: w, height: h)) {
            crown = top
        }
        return IDPortrait(photo: photo, mask: mask, chinY: chin, crownY: max(0, crown), centerX: fb.midX * w)
    }

    private static func render(_ img: UIImage) -> CGImage? {
        let k = min(1, 2400 / max(img.size.width, img.size.height, 1))
        let size = CGSize(width: (img.size.width * k).rounded(), height: (img.size.height * k).rounded())
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    /// First row (from the top) where the mask covers a fair part of the face's columns.
    private static func topOfMask(_ mask: CIImage, x0: CGFloat, x1: CGFloat, above: CGFloat, size: CGSize) -> CGFloat? {
        let sw = 200.0, k = sw / size.width
        let sh = (size.height * k).rounded()
        let small = mask.transformed(by: CGAffineTransform(scaleX: k, y: k))
        var px = [UInt8](repeating: 0, count: Int(sw * sh))
        CIContext(options: [.workingColorSpace: NSNull()]).render(small, toBitmap: &px, rowBytes: Int(sw),
            bounds: CGRect(x: 0, y: 0, width: sw, height: sh), format: .L8, colorSpace: nil)
        let c0 = max(0, Int(x0 * k)), c1 = min(Int(sw) - 1, Int(x1 * k))
        guard c1 > c0 else { return nil }
        let lastRow = Int(above * k)
        // Bitmap rows: row 0 is the top of the image.
        for r in 0..<max(0, min(lastRow, Int(sh))) {
            var on = 0
            for c in c0...c1 where px[r * Int(sw) + c] > 128 { on += 1 }
            if Double(on) / Double(c1 - c0 + 1) > 0.25 { return CGFloat(r) / k }
        }
        return nil
    }

    /// The finished photo. `zoom` > 1 makes the head larger; `shift` moves the photo (in mm).
    func render(_ spec: IDPhotoSpec, background: IDBackground, zoom: CGFloat, shift: CGSize, dpi: CGFloat, ci: CIContext) -> CGImage? {
        let outW = (spec.widthMM / 25.4 * dpi).rounded(), outH = (spec.heightMM / 25.4 * dpi).rounded()
        let pxPerMM = dpi / 25.4
        // Source pixels per mm of the photo.
        let srcPerMM: CGFloat
        let crownTop: CGFloat, cx: CGFloat
        if let chin = chinY, let crown = crownY, let x = centerX, chin > crown {
            srcPerMM = (chin - crown) / spec.headMM / zoom
            crownTop = crown; cx = x
        } else {
            // No face: fit the photo's width, centered.
            srcPerMM = size.width / spec.widthMM / zoom
            crownTop = size.height * 0.12; cx = size.width / 2
        }
        let cropW = spec.widthMM * srcPerMM, cropH = spec.heightMM * srcPerMM
        let left = cx - cropW / 2 - shift.width * srcPerMM
        let top = crownTop - spec.topMM * srcPerMM - shift.height * srcPerMM
        // Person over the background colour.
        var img = photo
        if let color = background.color {
            let bg = CIImage(color: CIColor(color: color))
            if let mask {
                img = photo.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mask])
            }
            img = img.cropped(to: photo.extent).composited(over: bg)
        } else {
            img = img.composited(over: CIImage(color: .white))
        }
        // Core Image's origin is bottom-left: flip the crop's top to bottom.
        let s = pxPerMM / srcPerMM
        let y0 = size.height - (top + cropH)
        let out = img.transformed(by: CGAffineTransform(translationX: -left, y: -y0))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
        return ci.createCGImage(out, from: CGRect(x: 0, y: 0, width: outW, height: outH),
                                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

enum IDPrintSheet {
    /// A 4×6 in (10×15 cm) sheet at 300 dpi filled with copies and thin cut lines.
    static func make(_ photo: CGImage, spec: IDPhotoSpec) -> (CGImage, Int)? {
        let dpi = 300.0
        let sheet = CGSize(width: 4 * dpi, height: 6 * dpi)
        let pw = spec.widthMM / 25.4 * dpi, ph = spec.heightMM / 25.4 * dpi
        let gap = 3 / 25.4 * dpi
        let cols = max(1, Int((sheet.width - gap) / (pw + gap)))
        let rows = max(1, Int((sheet.height - gap) / (ph + gap)))
        let totalW = CGFloat(cols) * pw + CGFloat(cols - 1) * gap
        let totalH = CGFloat(rows) * ph + CGFloat(rows - 1) * gap
        let x0 = (sheet.width - totalW) / 2, y0 = (sheet.height - totalH) / 2
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let img = UIGraphicsImageRenderer(size: sheet, format: f).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: sheet))
            let ui = UIImage(cgImage: photo)
            UIColor(white: 0.75, alpha: 1).setStroke()
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: x0 + CGFloat(c) * (pw + gap), y: y0 + CGFloat(r) * (ph + gap), width: pw, height: ph)
                    ui.draw(in: rect)
                    let p = UIBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
                    p.lineWidth = 0.6
                    p.stroke()
                }
            }
        }
        return img.cgImage.map { ($0, rows * cols) }
    }
}

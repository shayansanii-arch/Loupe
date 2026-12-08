import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// A close-up frame kept during the sweep.
struct Keyframe {
    var url: URL               // JPEG of the full-resolution frame
    var size: CGSize           // full-resolution frame size
    var frameToCanvas: Mat3    // full-res frame px (top-left origin) -> canvas px (top-left origin)
    var sharpness: Double
    var dpi: Double
    var gain: Double = 1       // brightness correction towards the overview
}

enum Stitcher {
    /// Warps `image` (extent origin 0, top-left pixel convention for `h`) onto a canvas of height `canvasHeight`.
    static func warp(_ image: CIImage, h: Mat3, canvasHeight: Double) -> CIImage {
        let w = image.extent.width, hh = image.extent.height
        func ci(_ p: Vec2) -> CIVector {
            let c = H3.apply(h, p)
            return CIVector(x: c.x, y: canvasHeight - c.y)
        }
        return image.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": ci(Vec2(0, 0)),
            "inputTopRight": ci(Vec2(Double(w), 0)),
            "inputBottomRight": ci(Vec2(Double(w), Double(hh))),
            "inputBottomLeft": ci(Vec2(0, Double(hh))),
        ])
    }

    /// Alpha mask that fades out towards the frame edges (frame centers are sharpest).
    static func featherMask(size: CGSize) -> CIImage {
        let f = min(size.width, size.height) * 0.08
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: f, dy: f)
        return CIImage(color: .white).cropped(to: rect)
            .applyingGaussianBlur(sigma: Double(f) / 2.5)
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Composites the keyframes over `base` (the upscaled overview, canvas sized, origin 0).
    static func stitch(base: CIImage, keyframes: [Keyframe], canvasSize: CGSize, context: CIContext,
                       progress: ((Double) -> Void)? = nil) -> CGImage? {
        let rect = CGRect(origin: .zero, size: canvasSize)
        var acc = base.cropped(to: rect)
        // Least sharp first, so the sharpest frames end on top.
        let ordered = keyframes.sorted { $0.sharpness < $1.sharpness }
        var mask: CIImage? = nil
        var maskSize = CGSize.zero
        let batch = 6
        var done = 0
        var current: CGImage? = nil
        for chunk in stride(from: 0, to: ordered.count, by: batch) {
            for kf in ordered[chunk..<min(chunk + batch, ordered.count)] {
                guard var img = CIImage(contentsOf: kf.url, options: [.applyOrientationProperty: true]) else { continue }
                img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
                if abs(kf.gain - 1) > 0.01 {
                    let g = CGFloat(min(1.5, max(0.67, kf.gain)))
                    img = img.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0),
                    ])
                }
                if mask == nil || maskSize != img.extent.size {
                    mask = featherMask(size: img.extent.size)
                    maskSize = img.extent.size
                }
                let masked = img.applyingFilter("CIBlendWithAlphaMask", parameters: [
                    kCIInputBackgroundImageKey: CIImage.empty(),
                    kCIInputMaskImageKey: mask!,
                ])
                let warped = warp(masked, h: kf.frameToCanvas, canvasHeight: Double(canvasSize.height))
                acc = warped.composited(over: acc).cropped(to: rect)
                done += 1
            }
            // Flatten every batch to keep memory bounded.
            guard let cg = context.createCGImage(acc, from: rect) else { return nil }
            current = cg
            acc = CIImage(cgImage: cg)
            progress?(Double(done) / Double(max(1, ordered.count)))
        }
        if current == nil { current = context.createCGImage(acc, from: rect) }
        return current
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.92, dpi: Double? = nil) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let d = dpi { props[kCGImagePropertyDPIWidth] = d; props[kCGImagePropertyDPIHeight] = d }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

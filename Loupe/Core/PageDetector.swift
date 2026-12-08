import Foundation
import CoreImage
import CoreVideo
import simd
import Vision

/// Finds the page outline with Vision and flattens it.
enum PageDetector {
    /// Page corners in pixel coordinates (top-left origin): TL, TR, BR, BL.
    static func detect(in pixelBuffer: CVPixelBuffer) -> [Vec2]? {
        let w = Double(CVPixelBufferGetWidth(pixelBuffer)), h = Double(CVPixelBufferGetHeight(pixelBuffer))
        return detect(handler: VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:]),
                      width: w, height: h)
    }

    static func detect(in image: CIImage) -> [Vec2]? {
        let e = image.extent
        let img = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        return detect(handler: VNImageRequestHandler(ciImage: img, options: [:]), width: e.width, height: e.height)
    }

    private static func detect(handler: VNImageRequestHandler, width w: Double, height h: Double) -> [Vec2]? {
        // Vision: normalized, origin bottom-left.
        func quad(_ o: VNRectangleObservation) -> [Vec2] {
            func p(_ c: CGPoint) -> Vec2 { Vec2(Double(c.x) * w, (1 - Double(c.y)) * h) }
            return [p(o.topLeft), p(o.topRight), p(o.bottomRight), p(o.bottomLeft)]
        }
        let seg = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([seg])) != nil, let r = seg.results?.first, r.confidence > 0.3 {
            let q = quad(r)
            if isPlausiblePage(q, width: w, height: h) { return q }
        }
        let rr = VNDetectRectanglesRequest()
        rr.minimumSize = 0.3
        rr.minimumAspectRatio = 0.3
        rr.maximumObservations = 4
        rr.minimumConfidence = 0.5
        if (try? handler.perform([rr])) != nil {
            for r in rr.results ?? [] {
                let q = quad(r)
                if isPlausiblePage(q, width: w, height: h) { return q }
            }
        }
        return nil
    }

    /// Rejects outlines that cannot be a page in the photo: too small, a thin strip, or not convex.
    static func isPlausiblePage(_ q: [Vec2], width w: Double, height h: Double) -> Bool {
        guard q.count == 4 else { return false }
        var area = 0.0
        var sign = 0.0
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4], c = q[(i + 2) % 4]
            area += a.x * b.y - b.x * a.y
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if cross == 0 { return false }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
        }
        guard abs(area) / 2 >= 0.12 * w * h else { return false }
        let size = nativeSize(of: q)
        let ratio = min(size.width, size.height) / max(size.width, size.height, 1)
        return ratio >= 0.4 || abs(area) / 2 >= 0.35 * w * h
    }

    /// Flattens the page to exactly `size` pixels (the page's aspect ratio comes from the paper size).
    static func rectify(_ image: CIImage, quad: [Vec2], size: CGSize) -> CIImage {
        let e = image.extent
        let img = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        func ci(_ p: Vec2) -> CIVector { CIVector(x: p.x, y: e.height - p.y) }
        let flat = img.applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": ci(quad[0]), "inputTopRight": ci(quad[1]),
            "inputBottomRight": ci(quad[2]), "inputBottomLeft": ci(quad[3]),
        ])
        let fe = flat.extent
        return flat
            .transformed(by: CGAffineTransform(translationX: -fe.minX, y: -fe.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / fe.width, y: size.height / fe.height))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Native resolution of the flattened page (average of opposite side lengths).
    static func nativeSize(of quad: [Vec2]) -> CGSize {
        let top = simd_length(quad[1] - quad[0]), bottom = simd_length(quad[2] - quad[3])
        let left = simd_length(quad[3] - quad[0]), right = simd_length(quad[2] - quad[1])
        return CGSize(width: (top + bottom) / 2, height: (left + right) / 2)
    }
}

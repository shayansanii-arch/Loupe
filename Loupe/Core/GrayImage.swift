import Foundation
import CoreImage
import CoreVideo

/// Small grayscale float image (values 0...1, top-left origin) used for tracking.
/// A value of -1 marks "no data" (outside the source image).
struct GrayImage {
    let width: Int
    let height: Int
    var pixels: [Float]

    init(width: Int, height: Int, pixels: [Float]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(width: Int, height: Int, fill: Float = 0) {
        self.init(width: width, height: height, pixels: [Float](repeating: fill, count: width * height))
    }

    @inline(__always) func at(_ x: Int, _ y: Int) -> Float { pixels[y * width + x] }

    /// Bilinear sample; -1 when outside.
    @inline(__always) func bilinear(_ x: Double, _ y: Double) -> Float {
        if x < 0 || y < 0 || x > Double(width - 1) || y > Double(height - 1) { return -1 }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        let i = y0 * width + x0
        let a = pixels[i], b = pixels[i + 1], c = pixels[i + width], d = pixels[i + width + 1]
        if a < 0 || b < 0 || c < 0 || d < 0 { return -1 }
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    func downsampled2() -> GrayImage {
        let w = width / 2, h = height / 2
        var out = [Float](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { src in
            for y in 0..<h {
                let r0 = (2 * y) * width, r1 = r0 + width
                for x in 0..<w {
                    let a = src[r0 + 2 * x], b = src[r0 + 2 * x + 1], c = src[r1 + 2 * x], d = src[r1 + 2 * x + 1]
                    out[y * w + x] = (a < 0 || b < 0 || c < 0 || d < 0) ? -1 : (a + b + c + d) * 0.25
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    func pyramid(levels: Int) -> [GrayImage] {
        var p = [self]
        for _ in 1..<levels { p.append(p.last!.downsampled2()) }
        return p
    }

    /// Separable box blur (edges clamped). Invalid pixels are left untouched.
    func boxBlurred(radius r: Int) -> GrayImage {
        guard r > 0 else { return self }
        var tmp = pixels
        var out = pixels
        let norm = 1 / Float(2 * r + 1)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                var s: Float = 0
                for k in -r...r { s += max(0, pixels[row + min(max(x + k, 0), width - 1)]) }
                tmp[row + x] = s * norm
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                var s: Float = 0
                for k in -r...r { s += tmp[min(max(y + k, 0), height - 1) * width + x] }
                if pixels[y * width + x] >= 0 { out[y * width + x] = s * norm }
            }
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    /// Mean absolute gradient: a cheap sharpness measure.
    func sharpness() -> Double {
        var s: Float = 0
        var n = 0
        let step = 2
        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let i = y * width + x
                s += abs(pixels[i + 1] - pixels[i - 1]) + abs(pixels[i + width] - pixels[i - width])
                n += 1
                x += step
            }
            y += step
        }
        return n > 0 ? Double(s) / Double(n) : 0
    }

    /// Box-averages the luma plane (plane 0 of a YpCbCr bi-planar buffer, or a one-channel buffer) by `factor`.
    static func fromLuma(_ pb: CVPixelBuffer, factor: Int) -> GrayImage {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let planar = CVPixelBufferIsPlanar(pb)
        let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0)! : CVPixelBufferGetBaseAddress(pb)!
        let bpr = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let fw = planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb)
        let fh = planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb)
        let w = fw / factor, h = fh / factor
        var out = [Float](repeating: 0, count: w * h)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let norm = 1 / Float(factor * factor * 255)
        // Sample a 2x2 subset of each block for speed when the factor is large.
        let step = factor >= 4 ? 2 : 1
        let corr = Float(step * step)
        for y in 0..<h {
            for x in 0..<w {
                var s = 0
                var yy = 0
                while yy < factor {
                    let row = src + (y * factor + yy) * bpr + x * factor
                    var xx = 0
                    while xx < factor { s += Int(row[xx]); xx += step }
                    yy += step
                }
                out[y * w + x] = Float(s) * norm * corr
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Renders a CIImage (stretched to width x height) as gray.
    static func render(_ image: CIImage, width: Int, height: Int, context: CIContext) -> GrayImage {
        let e = image.extent
        let img = image
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / e.width, y: CGFloat(height) / e.height))
        var buf = [UInt8](repeating: 0, count: width * height)
        context.render(img, toBitmap: &buf, rowBytes: width,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       format: .L8, colorSpace: nil)
        return GrayImage(width: width, height: height, pixels: buf.map { Float($0) / 255 })
    }
}

// Offline simulator: fakes a hand-held sweep over a page image and checks that
// SweepTracker follows the true camera pose. Run: Tools/SweepSim/run.sh <page.png>
import Foundation
import CoreImage
import simd

let args = CommandLine.arguments
guard args.count > 1, let pageCI = CIImage(contentsOf: URL(fileURLWithPath: args[1])) else {
    print("usage: sweepsim page.png"); exit(1)
}
let ctx = CIContext(options: [.useSoftwareRenderer: false])
let pw = Int(pageCI.extent.width), ph = Int(pageCI.extent.height)
let page = GrayImage.render(pageCI, width: pw, height: ph, context: ctx)
let pagePyr = page.pyramid(levels: 6)
let canvasDPI = 600.0
let W = 540, H = 960
let factor = 4

// Overview: ~2000 px wide, slightly blurred (a single far photo).
let ovW = 2000, ovH = Int(Double(ph) * 2000 / Double(pw))
let overview = GrayImage.render(pageCI.applyingGaussianBlur(sigma: 2).cropped(to: pageCI.extent), width: ovW, height: ovH, context: ctx)

var rng = SplitMix(seed: 7)
func rnd() -> Double { Double(rng.next() % 1_000_000) / 1_000_000 }

func renderFrame(_ hTrue: Mat3, gain: Float) -> GrayImage {
    let s = H3.localScale(hTrue, at: Vec2(Double(W) / 2, Double(H) / 2))
    let lvl = max(0, min(pagePyr.count - 1, Int(log2(max(1, s)))))
    let img = pagePyr[lvl]
    let ls = pow(0.5, Double(lvl))
    var out = GrayImage(width: W, height: H)
    for y in 0..<H {
        for x in 0..<W {
            let v = hTrue * SIMD3(Double(x), Double(y), 1)
            let cx = v.x / v.z, cy = v.y / v.z
            var g = img.bilinear(cx * ls, cy * ls)
            if g < 0 { g = 0.35 + 0.1 * Float(sin(cx * 0.05) * cos(cy * 0.07)) }
            let noise = Float(rnd() - 0.5) * 0.04
            out.pixels[y * W + x] = max(0, min(1, g * gain + noise))
        }
    }
    return out
}

/// Camera pose: frame center at canvas point c, scale s (canvas px per tracking px), rotation a, small tilt.
func pose(c: Vec2, s: Double, a: Double, tilt: Double) -> Mat3 {
    let toCenter = H3.translation(-Double(W) / 2, -Double(H) / 2)
    let rot = Mat3(rows: [SIMD3(cos(a), -sin(a), 0), SIMD3(sin(a), cos(a), 0), SIMD3(0, 0, 1)])
    let persp = Mat3(rows: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(tilt, tilt * 0.5, 1)])
    return H3.translation(c.x, c.y) * H3.scale(s) * rot * persp * toCenter
}

// Build path: zoom-in from full view, then serpentine rows.
var poses = [Mat3]()
let fullS = max(Double(ph) / Double(H), Double(pw) / Double(W)) * 1.15
let closeS = 3.3
let pageC = Vec2(Double(pw) / 2, Double(ph) / 2)
let rowH = Double(H) * closeS * 0.55
let colW = Double(W) * closeS
var rows = [Double]()
var yy = Double(H) * closeS * 0.42
while yy < Double(ph) - Double(H) * closeS * 0.3 { rows.append(yy); yy += rowH }
rows.append(Double(ph) - Double(H) * closeS * 0.42)
let xL = colW * 0.42, xR = Double(pw) - colW * 0.42
let startC = Vec2(xL, rows[0])
let zoomN = 45
for i in 0...zoomN {
    let t = Double(i) / Double(zoomN)
    let s = fullS * pow(closeS / fullS, t)
    let c = pageC + (startC - pageC) * t
    poses.append(pose(c: c, s: s, a: 0.02 * sin(t * 3), tilt: 0.00008 * (1 - t)))
}
let speed = 9.0 * closeS  // canvas px per frame
for (ri, ry) in rows.enumerated() {
    let goRight = ri % 2 == 0
    var x = goRight ? xL : xR
    let end = goRight ? xR : xL
    while goRight ? x < end : x > end {
        x += goRight ? speed : -speed
        let jitter = Vec2(rnd() - 0.5, rnd() - 0.5) * 6
        let f = Double(poses.count)
        poses.append(pose(c: Vec2(x, ry) + jitter, s: closeS * (1 + 0.04 * sin(f * 0.05)),
                          a: 0.03 * sin(f * 0.031), tilt: 0.00002 * sin(f * 0.07)))
    }
    if ri + 1 < rows.count {
        // move down to next row
        for k in 1...12 {
            let t = Double(k) / 12
            let f = Double(poses.count)
            poses.append(pose(c: Vec2(end, ry + (rows[ri + 1] - ry) * t), s: closeS,
                              a: 0.03 * sin(f * 0.031), tilt: 0))
        }
    }
}

let cfg = SweepTracker.Config(canvasWidth: pw, canvasHeight: ph, canvasDPI: canvasDPI, targetDPI: 600, trackingFactor: factor)
let tracker = SweepTracker(config: cfg, overview: overview)
var maxErr = 0.0, sumErr = 0.0, nErr = 0, keyframes = 0, lostFrames = 0
var keyErrMax = 0.0
var tTotal = 0.0
let doStitch = ProcessInfo.processInfo.environment["STITCH"] != nil
var kfs = [Keyframe]()
let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sweepsim-kf")
try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

func grayCG(_ g: GrayImage) -> CGImage {
    let bytes = g.pixels.map { UInt8(max(0, min(255, $0 * 255))) }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: g.width, height: g.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: g.width,
                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                   decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
func renderFull(_ hTrue: Mat3) -> GrayImage {
    let fw = W * factor, fh = H * factor
    var out = GrayImage(width: fw, height: fh)
    let hf = hTrue * H3.scale(1.0 / Double(factor))
    for y in 0..<fh { for x in 0..<fw {
        let v = hf * SIMD3(Double(x), Double(y), 1)
        let g = page.bilinear(v.x / v.z, v.y / v.z)
        out.pixels[y * fw + x] = g < 0 ? 0.35 : g
    }}
    return out
}
for (i, hTrue) in poses.enumerated() {
    let frame = renderFrame(hTrue, gain: Float(1 + 0.08 * sin(Double(i) * 0.1)))
    var quad: [Vec2]? = nil
    if tracker.needsDetection, let inv = Optional(hTrue.inverse) {
        let cs = [Vec2(0, 0), Vec2(Double(pw), 0), Vec2(Double(pw), Double(ph)), Vec2(0, Double(ph))]
        let q = cs.map { H3.apply(inv, $0) + Vec2(rnd() - 0.5, rnd() - 0.5) * 6 }
        if q.allSatisfy({ $0.x > 0 && $0.y > 0 && $0.x < Double(W) && $0.y < Double(H) }) { quad = q }
    }
    let t0 = Date()
    let info = tracker.process(frame, pageQuad: quad)
    tTotal += Date().timeIntervalSince(t0)
    if info.state == .tracking {
        let cs = [Vec2(0, 0), Vec2(Double(W), 0), Vec2(Double(W), Double(H)), Vec2(0, Double(H))]
        let err = zip(cs.map { H3.apply(hTrue, $0) }, info.quad).map { simd_length($0 - $1) }.max()!
        maxErr = max(maxErr, err); sumErr += err; nErr += 1
        if info.keep {
            keyframes += 1; keyErrMax = max(keyErrMax, err)
            if doStitch {
                let url = tmpDir.appendingPathComponent("kf\(i).jpg")
                _ = Stitcher.writeJPEG(grayCG(renderFull(hTrue)), to: url)
                kfs.append(Keyframe(url: url, size: CGSize(width: W * factor, height: H * factor),
                                    frameToCanvas: info.frameToCanvas * H3.scale(1.0 / Double(factor)),
                                    sharpness: info.sharpness, dpi: info.dpi))
            }
        }
    } else { lostFrames += 1 }
    if i % 25 == 0 || info.keep {
        print(String(format: "f%4d %@ dpi %4.0f mot %4.1f cov %3.0f%% new %.2f %@ %@ err %@",
                     i, "\(info.state)", info.dpi, info.motion, tracker.coverage * 100, info.newCoverage,
                     "\(info.hint)", info.keep ? "KEEP" : "    ",
                     info.state == .tracking ? String(format: "%.1f", zip([Vec2(0, 0), Vec2(Double(W), Double(H))].map { H3.apply(hTrue, $0) }, [info.quad[0], info.quad[2]]).map { simd_length($0 - $1) }.max()!) : "-"))
    }
}
print(String(format: "frames %d  tracked %d  lost %d  keyframes %d  coverage %.0f%%", poses.count, nErr, lostFrames, keyframes, tracker.coverage * 100))
print(String(format: "corner error (canvas px @600dpi): mean %.2f  max %.2f  max-at-keyframe %.2f", sumErr / Double(max(1, nErr)), maxErr, keyErrMax))
print(String(format: "avg tracker time per frame: %.1f ms", tTotal / Double(poses.count) * 1000))

if doStitch {
    let t0 = Date()
    let ovCI = CIImage(cgImage: grayCG(overview))
    let base = ovCI.transformed(by: CGAffineTransform(scaleX: CGFloat(pw) / CGFloat(ovW), y: CGFloat(ph) / CGFloat(ovH)))
    let cg = Stitcher.stitch(base: base, keyframes: kfs, canvasSize: CGSize(width: pw, height: ph), context: ctx)!
    print(String(format: "stitch time %.1f s", Date().timeIntervalSince(t0)))
    _ = Stitcher.writeJPEG(cg, to: URL(fileURLWithPath: "stitched.jpg"))
    let st = GrayImage.render(CIImage(cgImage: cg), width: pw, height: ph, context: ctx)
    let bs = GrayImage.render(base, width: pw, height: ph, context: ctx)
    func err(_ a: GrayImage) -> Double {
        var s = 0.0; var n = 0
        for y in stride(from: ph / 10, to: ph * 9 / 10, by: 2) { for x in stride(from: pw / 10, to: pw * 9 / 10, by: 2) {
            s += Double(abs(a.at(x, y) - page.at(x, y))); n += 1 } }
        return s / Double(n) * 255
    }
    print(String(format: "mean abs error vs original (0-255): single overview %.2f  stitched %.2f", err(bs), err(st)))
}

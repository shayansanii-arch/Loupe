// Offline simulator for the multi-shot scan: fakes hand-held close-up photos around each
// target tile and checks that ShotLocalizer places them on the page, then stitches.
// Run: Tools/SweepSim/run.sh page.png   (STITCH=1 to also write stitched.jpg)
import Foundation
import CoreImage
import simd

let args = CommandLine.arguments
guard args.count > 1, let pageCI = CIImage(contentsOf: URL(fileURLWithPath: args[1])) else {
    print("usage: sweepsim page.png"); exit(1)
}
let ctx = CIContext()
let pw = Int(pageCI.extent.width), ph = Int(pageCI.extent.height)
let page = GrayImage.render(pageCI, width: pw, height: ph, context: ctx)
let pagePyr = page.pyramid(levels: 6)
let ovW = 2400, ovH = Int(Double(ph) * 2400 / Double(pw))
let overview = GrayImage.render(pageCI.applyingGaussianBlur(sigma: 1.5).cropped(to: pageCI.extent), width: ovW, height: ovH, context: ctx)
let loc = ShotLocalizer(overview: overview, canvasWidth: Double(pw), canvasHeight: Double(ph))
var rng = SplitMix(seed: 11)
func rnd() -> Double { Double(rng.next() % 1_000_000) / 1_000_000 }

func render(_ h: Mat3, _ w: Int, _ hh: Int, gain: Float) -> GrayImage {
    let s = H3.localScale(h, at: Vec2(Double(w) / 2, Double(hh) / 2))
    let lvl = max(0, min(pagePyr.count - 1, Int(log2(max(1, s)))))
    let img = pagePyr[lvl], ls = pow(0.5, Double(lvl))
    var out = GrayImage(width: w, height: hh)
    for y in 0..<hh { for x in 0..<w {
        let v = h * SIMD3(Double(x), Double(y), 1)
        var g = img.bilinear(v.x / v.z * ls, v.y / v.z * ls)
        if g < 0 { g = 0.3 }
        out.pixels[y * w + x] = max(0, min(1, g * gain + Float(rnd() - 0.5) * 0.04))
    }}
    return out
}

let doStitch = ProcessInfo.processInfo.environment["STITCH"] != nil
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shotsim")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
func grayCG(_ g: GrayImage) -> CGImage {
    let bytes = g.pixels.map { UInt8(max(0, min(255, $0 * 255))) }
    return CGImage(width: g.width, height: g.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: g.width,
                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                   provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)!
}

let LW = 540, LH = 720, RW = 1512, RH = 2016
var ok = 0, total = 0, maxErr = 0.0, sumErr = 0.0, tTotal = 0.0
var kfs = [Keyframe]()
for (cols, rows, trials) in [(2, 2, 6), (2, 3, 4), (3, 3, 3)] {
    let plan = ShotPlan(cols: cols, rows: rows, canvasWidth: Double(pw), canvasHeight: Double(ph))
    let s0 = plan.idealScale(frameWidth: LW, frameHeight: LH)
    for t in 0..<trials {
        for i in 0..<plan.count {
            let tile = plan.tile(i)
            // User error: off-center up to 30% of the tile, distance +-25%, rotation +-5 deg, slight tilt.
            let c = plan.center(i) + Vec2((rnd() - 0.5) * 0.6 * Double(tile.width), (rnd() - 0.5) * 0.6 * Double(tile.height))
            let s = s0 * (0.8 + rnd() * 0.45)
            let a = (rnd() - 0.5) * 0.17
            let tilt = (rnd() - 0.5) * 0.0004
            let persp = Mat3(rows: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(tilt, tilt * 0.6, 1)])
            let rot = Mat3(rows: [SIMD3(cos(a), -sin(a), 0), SIMD3(sin(a), cos(a), 0), SIMD3(0, 0, 1)])
            let hLow = H3.translation(c.x, c.y) * H3.scale(s) * rot * persp * H3.translation(-Double(LW) / 2, -Double(LH) / 2)
            let ratio = Double(RW) / Double(LW)
            let hHigh = hLow * H3.scale(1 / ratio)
            let gain = Float(0.85 + rnd() * 0.3)
            let low = render(hLow, LW, LH, gain: gain)
            let high = render(hHigh, RW, RH, gain: gain)
            let t0 = Date()
            let guesses = ShotLocalizer.guesses(center: plan.center(i), frameWidth: LW, frameHeight: LH,
                                                scales: [0.8, 0.9, 1.0, 1.11, 1.25].map { $0 * s0 }, rotations: [0, -0.05, 0.05])
            var fix = loc.locate(low, guesses: guesses)
            if let f = fix { fix = loc.refine(high, guess: f.h * H3.scale(1 / ratio)) ?? Fix_low(f, ratio) }
            tTotal += Date().timeIntervalSince(t0)
            total += 1
            if let f = fix {
                let cs = [Vec2(0, 0), Vec2(Double(RW), 0), Vec2(Double(RW), Double(RH)), Vec2(0, Double(RH))]
                let err = zip(cs.map { H3.apply(hHigh, $0) }, cs.map { H3.apply(f.h, $0) }).map { simd_length($0 - $1) }.max()!
                if err < 10 { ok += 1 } else { print("  bad placement \(cols)x\(rows) tile \(i): err \(Int(err)) px") }
                maxErr = max(maxErr, err); sumErr += err
                if doStitch && cols == 2 && rows == 2 && t == 0 {
                    let url = tmp.appendingPathComponent("t\(i).jpg")
                    _ = Stitcher.writeJPEG(grayCG(high), to: url)
                    kfs.append(Keyframe(url: url, size: CGSize(width: RW, height: RH), frameToCanvas: f.h,
                                        sharpness: 1, dpi: 0, gain: f.gain))
                }
            } else { print("  not found \(cols)x\(rows) tile \(i)") }
        }
    }
}
func Fix_low(_ f: ShotLocalizer.Fix, _ ratio: Double) -> ShotLocalizer.Fix {
    var g = f; g.h = f.h * H3.scale(1 / ratio); return g
}
print(String(format: "placed %d / %d shots (error < 10 canvas px @600dpi)", ok, total))
print(String(format: "corner error: mean %.2f px, max %.2f px; avg %.0f ms per shot (Mac)", sumErr / Double(max(1, total)), maxErr, tTotal / Double(total) * 1000))
if doStitch {
    let base = CIImage(cgImage: grayCG(overview)).transformed(by: CGAffineTransform(scaleX: CGFloat(pw) / CGFloat(ovW), y: CGFloat(ph) / CGFloat(ovH)))
    let cg = Stitcher.stitch(base: base, keyframes: kfs, canvasSize: CGSize(width: pw, height: ph), context: ctx)!
    _ = Stitcher.writeJPEG(cg, to: URL(fileURLWithPath: "stitched.jpg"))
    print("wrote stitched.jpg")
}

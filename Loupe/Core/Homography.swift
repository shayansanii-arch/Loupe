import Foundation
import simd

/// 3x3 homography in pixel coordinates (origin top-left, y down).
typealias Mat3 = simd_double3x3
typealias Vec2 = SIMD2<Double>

enum H3 {
    static let identity = matrix_identity_double3x3

    static func translation(_ tx: Double, _ ty: Double) -> Mat3 {
        Mat3(rows: [SIMD3(1, 0, tx), SIMD3(0, 1, ty), SIMD3(0, 0, 1)])
    }

    static func scale(_ s: Double) -> Mat3 {
        Mat3(rows: [SIMD3(s, 0, 0), SIMD3(0, s, 0), SIMD3(0, 0, 1)])
    }

    static func scale(_ sx: Double, _ sy: Double) -> Mat3 {
        Mat3(rows: [SIMD3(sx, 0, 0), SIMD3(0, sy, 0), SIMD3(0, 0, 1)])
    }

    @inline(__always)
    static func apply(_ h: Mat3, _ p: Vec2) -> Vec2 {
        let v = h * SIMD3(p.x, p.y, 1)
        return Vec2(v.x / v.z, v.y / v.z)
    }

    static func normalized(_ h: Mat3) -> Mat3 {
        let z = h.columns.2.z
        return abs(z) > 1e-12 ? h * (1 / z) : h
    }

    /// Change of coordinates: H expressed at a pyramid level scaled by `s` (e.g. 0.5).
    static func atScale(_ h: Mat3, _ s: Double) -> Mat3 {
        scale(s) * h * scale(1 / s)
    }

    /// Local linear scale (sqrt of Jacobian determinant) at point p.
    static func localScale(_ h: Mat3, at p: Vec2) -> Double {
        let e = 1.0
        let a = apply(h, p), bx = apply(h, p + Vec2(e, 0)), by = apply(h, p + Vec2(0, e))
        let dx = bx - a, dy = by - a
        return sqrt(abs(dx.x * dy.y - dx.y * dy.x))
    }

    /// Homography that maps the 4 `src` points onto the 4 `dst` points (or least squares for more).
    static func fit(_ src: [Vec2], _ dst: [Vec2]) -> Mat3? {
        let n = src.count
        guard n >= 4, dst.count == n else { return nil }
        let (ts, sn) = normalize(src)
        let (td, dn) = normalize(dst)
        // Normal equations for h (8 unknowns, h33 = 1).
        var ata = [Double](repeating: 0, count: 64)
        var atb = [Double](repeating: 0, count: 8)
        for i in 0..<n {
            let x = sn[i].x, y = sn[i].y, u = dn[i].x, v = dn[i].y
            let r1: [Double] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            let r2: [Double] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            for a in 0..<8 {
                atb[a] += r1[a] * u + r2[a] * v
                for b in 0..<8 { ata[a * 8 + b] += r1[a] * r1[b] + r2[a] * r2[b] }
            }
        }
        guard let h = solve8(ata, atb) else { return nil }
        let hn = Mat3(rows: [SIMD3(h[0], h[1], h[2]), SIMD3(h[3], h[4], h[5]), SIMD3(h[6], h[7], 1)])
        let full = td.inverse * hn * ts
        let r = normalized(full)
        if !r.columns.0.x.isFinite { return nil }
        return r
    }

    private static func normalize(_ pts: [Vec2]) -> (Mat3, [Vec2]) {
        var c = Vec2(0, 0)
        for p in pts { c += p }
        c /= Double(pts.count)
        var d = 0.0
        for p in pts { d += simd_length(p - c) }
        d /= Double(pts.count)
        let s = d > 1e-9 ? sqrt(2) / d : 1
        let t = Mat3(rows: [SIMD3(s, 0, -s * c.x), SIMD3(0, s, -s * c.y), SIMD3(0, 0, 1)])
        return (t, pts.map { ($0 - c) * s })
    }

    private static func solve8(_ a0: [Double], _ b0: [Double]) -> [Double]? {
        var a = a0, b = b0
        let n = 8
        for col in 0..<n {
            var piv = col
            var best = abs(a[col * n + col])
            for r in (col + 1)..<n where abs(a[r * n + col]) > best { best = abs(a[r * n + col]); piv = r }
            if best < 1e-12 { return nil }
            if piv != col {
                for k in 0..<n { a.swapAt(col * n + k, piv * n + k) }
                b.swapAt(col, piv)
            }
            let d = a[col * n + col]
            for r in 0..<n where r != col {
                let f = a[r * n + col] / d
                if f == 0 { continue }
                for k in col..<n { a[r * n + k] -= f * a[col * n + k] }
                b[r] -= f * b[col]
            }
        }
        return (0..<n).map { b[$0] / a[$0 * n + $0] }
    }

    /// Robust fit. Returns the homography and inlier mask.
    static func ransac(_ src: [Vec2], _ dst: [Vec2], threshold: Double, iterations: Int = 300) -> (Mat3, [Bool])? {
        let n = src.count
        guard n >= 6 else { return nil }
        var rng = SplitMix(seed: UInt64(n) &* 2654435761)
        var bestCount = 0
        var bestMask = [Bool](repeating: false, count: n)
        let t2 = threshold * threshold
        for _ in 0..<iterations {
            var idx = Set<Int>()
            while idx.count < 4 { idx.insert(Int(rng.next() % UInt64(n))) }
            let ids = Array(idx)
            let s = ids.map { src[$0] }, d = ids.map { dst[$0] }
            if degenerate(s) || degenerate(d) { continue }
            guard let h = fit(s, d) else { continue }
            var count = 0
            var mask = [Bool](repeating: false, count: n)
            for i in 0..<n {
                let e = apply(h, src[i]) - dst[i]
                if simd_length_squared(e) < t2 { mask[i] = true; count += 1 }
            }
            if count > bestCount { bestCount = count; bestMask = mask }
            if bestCount > n * 9 / 10 { break }
        }
        guard bestCount >= 6 else { return nil }
        // Refit on inliers, then recompute inliers once.
        var s = [Vec2](), d = [Vec2]()
        for i in 0..<n where bestMask[i] { s.append(src[i]); d.append(dst[i]) }
        guard var h = fit(s, d) else { return nil }
        var mask = [Bool](repeating: false, count: n)
        s.removeAll(); d.removeAll()
        for i in 0..<n where simd_length_squared(apply(h, src[i]) - dst[i]) < t2 {
            mask[i] = true; s.append(src[i]); d.append(dst[i])
        }
        if s.count >= 6, let h2 = fit(s, d) { h = h2 }
        return (h, mask)
    }

    private static func degenerate(_ p: [Vec2]) -> Bool {
        func area(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
            abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
        }
        let m = 20.0
        return area(p[0], p[1], p[2]) < m || area(p[0], p[1], p[3]) < m
            || area(p[0], p[2], p[3]) < m || area(p[1], p[2], p[3]) < m
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

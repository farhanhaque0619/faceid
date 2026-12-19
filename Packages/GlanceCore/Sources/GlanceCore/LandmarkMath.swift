// Planar geometry for alignment and the flat-vs-3D liveness cue.
//
// The normalized-DLT homography with Tukey reweighting and the closed-form
// similarity solve follow the approach of the Glance reference implementation
// (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou).

import CoreGraphics
import Foundation

public enum LandmarkMath {
    public static func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    public static func centroid(_ points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        let n = CGFloat(points.count)
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }

    // MARK: Similarity (rotation + uniform scale + translation)

    /// Least-squares similarity transform, used to place eyes, nose and mouth on
    /// the ArcFace template. Closed form via complex-number Procrustes.
    public static func similarity(from source: [CGPoint], to target: [CGPoint]) -> CGAffineTransform? {
        guard source.count == target.count, source.count >= 2,
              let s = centroid(source), let t = centroid(target) else { return nil }
        var real: CGFloat = 0, imaginary: CGFloat = 0, energy: CGFloat = 0
        for (p, q) in zip(source, target) {
            let px = p.x - s.x, py = p.y - s.y, qx = q.x - t.x, qy = q.y - t.y
            real += qx * px + qy * py
            imaginary += qy * px - qx * py
            energy += px * px + py * py
        }
        guard energy > 1e-9 else { return nil }
        let a = real / energy, b = imaginary / energy
        return CGAffineTransform(
            a: a, b: b, c: -b, d: a,
            tx: t.x - (a * s.x - b * s.y), ty: t.y - (b * s.x + a * s.y)
        )
    }

    // MARK: Homography

    /// The only motion a flat picture can show, however it is moved or tilted.
    public struct Homography: Sendable {
        /// Row-major 3x3.
        let m: [CGFloat]

        public func apply(_ p: CGPoint) -> CGPoint {
            let w = m[6] * p.x + m[7] * p.y + m[8]
            guard abs(w) > 1e-12 else { return p }
            return CGPoint(x: (m[0] * p.x + m[1] * p.y + m[2]) / w, y: (m[3] * p.x + m[4] * p.y + m[5]) / w)
        }
    }

    /// Robust fit: one badly jittered landmark can't drag the plane with it.
    public static func robustHomography(from source: [CGPoint], to target: [CGPoint]) -> Homography? {
        guard source.count >= 6, var fit = homography(from: source, to: target, weights: nil) else { return nil }
        for _ in 0..<2 {
            let residuals = zip(source, target).map { hypot($1.x - fit.apply($0).x, $1.y - fit.apply($0).y) }
            let cutoff = 4.685 * 1.4826 * max(median(residuals), 1e-4)
            let weights = residuals.map { r -> CGFloat in
                let u = r / cutoff
                return u >= 1 ? 0 : (1 - u * u) * (1 - u * u)
            }
            guard weights.filter({ $0 > 0 }).count >= 6,
                  let refined = homography(from: source, to: target, weights: weights) else { break }
            fit = refined
        }
        return fit
    }

    static func homography(from source: [CGPoint], to target: [CGPoint], weights: [CGFloat]?) -> Homography? {
        guard source.count == target.count, source.count >= 4,
              let ns = Normalizer(source), let nt = Normalizer(target) else { return nil }
        var ata = [CGFloat](repeating: 0, count: 64)
        var atb = [CGFloat](repeating: 0, count: 8)
        for i in source.indices {
            let w = (weights?[i] ?? 1).squareRoot()
            guard w > 0 else { continue }
            let p = ns.apply(source[i]), q = nt.apply(target[i])
            let rows: [([CGFloat], CGFloat)] = [
                ([p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y], q.x),
                ([0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y], q.y),
            ]
            for (row, rhs) in rows {
                for a in 0..<8 {
                    atb[a] += row[a] * rhs * w * w
                    for b in 0..<8 { ata[a * 8 + b] += row[a] * row[b] * w * w }
                }
            }
        }
        guard let h = solve(ata, atb) else { return nil }
        // H = inverse(Nt) * Hn * Ns
        let hn = h + [1]
        let sourceMatrix = [ns.scale, 0, -ns.scale * ns.center.x, 0, ns.scale, -ns.scale * ns.center.y, 0, 0, 1]
        let inverseTarget = [1 / nt.scale, 0, nt.center.x, 0, 1 / nt.scale, nt.center.y, 0, 0, 1]
        return Homography(m: multiply(inverseTarget, multiply(hn, sourceMatrix)))
    }

    private struct Normalizer {
        let center: CGPoint
        let scale: CGFloat

        init?(_ points: [CGPoint]) {
            guard let c = LandmarkMath.centroid(points) else { return nil }
            let spread = points.reduce(0) { $0 + hypot($1.x - c.x, $1.y - c.y) } / CGFloat(points.count)
            guard spread > 1e-8 else { return nil }
            center = c
            scale = CGFloat(2).squareRoot() / spread
        }

        func apply(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - center.x) * scale, y: (p.y - center.y) * scale)
        }
    }

    private static func multiply(_ a: [CGFloat], _ b: [CGFloat]) -> [CGFloat] {
        var out = [CGFloat](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { out[r * 3 + c] += a[r * 3 + k] * b[k * 3 + c] } } }
        return out
    }

    /// Gaussian elimination with partial pivoting on an n x n row-major system.
    static func solve(_ matrix: [CGFloat], _ rhs: [CGFloat]) -> [CGFloat]? {
        let n = rhs.count
        guard matrix.count == n * n else { return nil }
        var a = matrix, b = rhs
        for k in 0..<n {
            guard let pivot = (k..<n).max(by: { abs(a[$0 * n + k]) < abs(a[$1 * n + k]) }),
                  abs(a[pivot * n + k]) > 1e-12 else { return nil }
            if pivot != k {
                for j in 0..<n { a.swapAt(k * n + j, pivot * n + j) }
                b.swapAt(k, pivot)
            }
            for i in (k + 1)..<max(n, k + 1) {
                let factor = a[i * n + k] / a[k * n + k]
                for j in k..<n { a[i * n + j] -= factor * a[k * n + j] }
                b[i] -= factor * b[k]
            }
        }
        var x = [CGFloat](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[i]
            for j in (i + 1)..<max(n, i + 1) { sum -= a[i * n + j] * x[j] }
            x[i] = sum / a[i * n + i]
        }
        return x
    }
}

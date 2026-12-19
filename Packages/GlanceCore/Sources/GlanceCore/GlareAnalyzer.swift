// Glare measurement. The specular/sheen split and the idea of measuring only
// inside a face oval with the eyes and mouth cut out follow the Glance reference
// implementation (https://github.com/jonnyoo/glance, MIT, (c) 2026 Jonathan Zhou).

import CoreGraphics
import Foundation

public struct GlareSample: Sendable, Equatable {
    /// Face width in real camera pixels, before any downsampling.
    public let nativeFaceWidth: CGFloat
    /// Share of the face that is blown-out, colorless white.
    public let specularFraction: CGFloat
    /// Share of that white inside its densest 3x3 block of an 8x8 grid: near 1 is
    /// one patch, low is scattered shine. A block, not a single cell, so a large
    /// reflection isn't scored weaker than a small one for spanning several cells.
    public let specularConcentration: CGFloat
    /// Largest connected area lit by light that isn't skin-colored, as a share of the face.
    public let largestSheenPatch: CGFloat

    public init(nativeFaceWidth: CGFloat, specularFraction: CGFloat, specularConcentration: CGFloat, largestSheenPatch: CGFloat) {
        self.nativeFaceWidth = nativeFaceWidth
        self.specularFraction = specularFraction
        self.specularConcentration = specularConcentration
        self.largestSheenPatch = largestSheenPatch
    }
}

/// The skin area to inspect: an oval with holes for eyes and mouth, whose whites
/// and teeth are bright and colorless on every living person.
public struct FaceMask: Sendable {
    public var center: CGPoint
    public var radiusX: CGFloat
    public var radiusY: CGFloat
    public var roll: CGFloat
    public var holes: [CGRect]

    public init(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, roll: CGFloat = 0, holes: [CGRect] = []) {
        self.center = center
        self.radiusX = radiusX
        self.radiusY = radiusY
        self.roll = roll
        self.holes = holes
    }

    func contains(_ x: CGFloat, _ y: CGFloat, cosine: CGFloat, sine: CGFloat) -> Bool {
        let dx = x - center.x, dy = y - center.y
        let u = (dx * cosine + dy * sine) / radiusX, v = (dy * cosine - dx * sine) / radiusY
        guard u * u + v * v < 1 else { return false }
        for hole in holes {
            let hx = (x - hole.midX) / max(hole.width / 2, 1), hy = (y - hole.midY) / max(hole.height / 2, 1)
            if hx * hx + hy * hy < 1 { return false }
        }
        return true
    }
}

public enum GlareAnalyzer {
    /// `pixels` is tightly packed RGBX8, `width * height * 4` bytes, top row first.
    public static func analyze(pixels: UnsafeRawBufferPointer, width: Int, height: Int, mask: FaceMask, nativeFaceWidth: CGFloat) -> GlareSample? {
        guard width > 8, height > 8, pixels.count >= width * height * 4, mask.radiusX > 4, mask.radiusY > 4 else { return nil }
        let cosine = cos(mask.roll), sine = sin(mask.roll)
        let count = width * height
        var luma = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)
        var red = [Float](repeating: 0, count: count)
        var inside = [Bool](repeating: false, count: count)
        var specular = [Bool](repeating: false, count: count)

        var lumaHistogram = [Int](repeating: 0, count: 256)
        var blueHistogram = lumaHistogram, redHistogram = lumaHistogram
        var faceCount = 0, specularCount = 0, skinCount = 0
        var grid = [Int](repeating: 0, count: 64)
        let originX = mask.center.x - mask.radiusX, originY = mask.center.y - mask.radiusY

        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let r = Float(pixels[i * 4]), g = Float(pixels[i * 4 + 1]), b = Float(pixels[i * 4 + 2])
                let l = 0.299 * r + 0.587 * g + 0.114 * b
                luma[i] = l
                guard mask.contains(CGFloat(x) + 0.5, CGFloat(y) + 0.5, cosine: cosine, sine: sine) else { continue }
                inside[i] = true
                faceCount += 1
                let cb = -0.168736 * r - 0.331264 * g + 0.5 * b
                let cr = 0.5 * r - 0.418688 * g - 0.081312 * b
                blue[i] = cb
                red[i] = cr
                if l >= 235, abs(cb) <= 10, abs(cr) <= 10 {
                    specular[i] = true
                    specularCount += 1
                    let gx = min(7, max(0, Int((CGFloat(x) - originX) / (mask.radiusX / 4))))
                    let gy = min(7, max(0, Int((CGFloat(y) - originY) / (mask.radiusY / 4))))
                    grid[gy * 8 + gx] += 1
                } else {
                    lumaHistogram[bin(l)] += 1
                    blueHistogram[bin(cb + 128)] += 1
                    redHistogram[bin(cr + 128)] += 1
                    skinCount += 1
                }
            }
        }
        guard faceCount > 200 else { return nil }

        let sheen = largestSheenPatch(
            luma: luma, blue: blue, red: red, inside: inside, specular: specular, width: width, height: height, mask: mask,
            skinLuma: median(lumaHistogram, skinCount), skinBlue: median(blueHistogram, skinCount) - 128,
            skinRed: median(redHistogram, skinCount) - 128, skinCount: skinCount
        )
        return GlareSample(
            nativeFaceWidth: nativeFaceWidth,
            specularFraction: CGFloat(specularCount) / CGFloat(faceCount),
            specularConcentration: specularCount > 0 ? CGFloat(densestBlock(grid)) / CGFloat(specularCount) : 0,
            largestSheenPatch: CGFloat(sheen) / CGFloat(faceCount)
        )
    }

    /// A screen reflected in glass is a tinted veil that never clips to white.
    /// It shows up as an area both brighter than the skin around it and pulled
    /// away from this face's own skin color, so no fixed skin tone is assumed.
    private static func largestSheenPatch(
        luma: [Float], blue: [Float], red: [Float], inside: [Bool], specular: [Bool], width: Int, height: Int,
        mask: FaceMask, skinLuma: Float, skinBlue: Float, skinRed: Float, skinCount: Int
    ) -> Int {
        let chroma = skinBlue * skinBlue + skinRed * skinRed
        // Grayscale or infrared feeds have no skin color to compare against.
        guard skinCount >= 200, chroma >= 36 else { return 0 }
        let mean = boxMean(luma, width: width, height: height, radius: max(3, Int(min(mask.radiusX, mask.radiusY) / 4)))
        let cell = max(2, Int(mask.radiusX / 10))
        let columns = (width + cell - 1) / cell, rows = (height + cell - 1) / cell
        var facePixels = [Int](repeating: 0, count: columns * rows), sheenPixels = facePixels
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                guard inside[i] else { continue }
                let c = (y / cell) * columns + x / cell
                facePixels[c] += 1
                guard !specular[i], luma[i] >= skinLuma * 0.7, luma[i] - mean[i] >= 8,
                      (blue[i] * skinBlue + red[i] * skinRed) / chroma <= 0.4 else { continue }
                sheenPixels[c] += 1
            }
        }
        // Largest 4-connected group of cells that are mostly sheen.
        var largest = 0
        var visited = [Bool](repeating: false, count: columns * rows)
        func active(_ c: Int) -> Bool { facePixels[c] > 0 && Float(sheenPixels[c]) >= 0.35 * Float(facePixels[c]) }
        for start in 0..<(columns * rows) where !visited[start] && active(start) {
            var stack = [start], size = 0
            visited[start] = true
            while let c = stack.popLast() {
                size += sheenPixels[c]
                let cx = c % columns, cy = c / columns
                for (nx, ny) in [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)]
                where nx >= 0 && ny >= 0 && nx < columns && ny < rows {
                    let n = ny * columns + nx
                    if !visited[n], active(n) {
                        visited[n] = true
                        stack.append(n)
                    }
                }
            }
            largest = max(largest, size)
        }
        return largest
    }

    private static func densestBlock(_ grid: [Int]) -> Int {
        var best = 0
        for y in 0...5 {
            for x in 0...5 {
                var sum = 0
                for dy in 0..<3 { for dx in 0..<3 { sum += grid[(y + dy) * 8 + x + dx] } }
                best = max(best, sum)
            }
        }
        return best
    }

    private static func bin(_ value: Float) -> Int { min(255, max(0, Int(value))) }

    private static func median(_ histogram: [Int], _ count: Int) -> Float {
        var seen = 0
        for (index, n) in histogram.enumerated() {
            seen += n
            if count > 0, seen * 2 >= count { return Float(index) + 0.5 }
        }
        return 0
    }

    private static func boxMean(_ values: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        let stride = width + 1
        var integral = [Double](repeating: 0, count: stride * (height + 1))
        for y in 0..<height {
            var row = 0.0
            for x in 0..<width {
                row += Double(values[y * width + x])
                integral[(y + 1) * stride + x + 1] = integral[y * stride + x + 1] + row
            }
        }
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let top = max(0, y - radius), bottom = min(height, y + radius + 1)
            for x in 0..<width {
                let left = max(0, x - radius), right = min(width, x + radius + 1)
                let sum = integral[bottom * stride + right] - integral[top * stride + right]
                    - integral[bottom * stride + left] + integral[top * stride + left]
                out[y * width + x] = Float(sum / Double((bottom - top) * (right - left)))
            }
        }
        return out
    }
}

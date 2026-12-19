// A ray-marched 3D head for exercising the real Vision, alignment and Core ML
// code without a camera or anyone's photos. Crude, but truly three-dimensional:
// turning it produces real parallax, which a flat copy of the same picture lacks.

import CoreVideo
import Foundation
import simd

nonisolated struct HeadPose { var yaw: Float = 0, pitch: Float = 0, roll: Float = 0, eyesClosed: Float = 0 }

/// Proportions, so different "people" can be generated.
nonisolated struct HeadShape {
    var width: Float = 0.74, jaw: Float = 0.5, noseLength: Float = 0.30, noseWidth: Float = 0.105, eyeSpacing: Float = 0.30
    var browHeight: Float = 0.2, mouthWidth: Float = 0.24, skin: SIMD3<Float> = [0.80, 0.58, 0.46], hair: SIMD3<Float> = [0.13, 0.09, 0.07]
}

nonisolated enum SyntheticHead {
    private static func smoothMin(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }
    private static func ellipsoid(_ p: SIMD3<Float>, _ r: SIMD3<Float>) -> Float {
        let k0 = length(p / r), k1 = length(p / (r * r))
        return k1 > 1e-6 ? k0 * (k0 - 1) / k1 : -min(r.x, min(r.y, r.z))
    }
    private static func capsule(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ra: Float, _ rb: Float) -> Float {
        let pa = p - a, ba = b - a, h = simd_clamp(dot(pa, ba) / dot(ba, ba), 0, 1)
        return length(pa - ba * h) - (ra + (rb - ra) * h)
    }

    /// Head space: +x image-right, +y up, +z toward the camera. Returns distance and material.
    static func scene(_ p: SIMD3<Float>, _ s: HeadShape, _ closed: Float) -> (Float, Int) {
        let m = SIMD3<Float>(abs(p.x), p.y, p.z)
        var skin = ellipsoid(p - [0, 0.18, -0.08], [s.width, 0.92, 0.86])
        skin = smoothMin(skin, ellipsoid(p - [0, -0.48, 0.10], [s.jaw, 0.50, 0.60]), 0.30)
        skin = smoothMin(skin, ellipsoid(p - [0, -0.84, 0.42], [0.19, 0.14, 0.18]), 0.20)
        skin = smoothMin(skin, ellipsoid(m - [0.36, -0.14, 0.52], [0.17, 0.13, 0.15]), 0.18)
        // Eye sockets
        skin = -smoothMin(-skin, ellipsoid(m - [s.eyeSpacing, 0.10, 0.84], [0.17, 0.10, 0.13]), 0.12)
        // Brow ridge and nose
        skin = smoothMin(skin, capsule(m, [0.10, s.browHeight + 0.05, 0.75], [0.42, s.browHeight + 0.08, 0.60], 0.05, 0.04), 0.10)
        skin = smoothMin(skin, capsule(p, [0, 0.12, 0.74], [0, -0.22, 0.76 + s.noseLength * 0.8], 0.05, s.noseWidth * 0.85), 0.09)
        skin = smoothMin(skin, length(m - [s.noseWidth * 0.85, -0.25, 0.82]) - 0.062, 0.05)
        skin = -smoothMin(-skin, length(m - [0.05, -0.315, 0.90]) - 0.026, 0.02)
        // Ears, neck
        skin = smoothMin(skin, ellipsoid(m - [s.width + 0.02, 0.02, -0.10], [0.07, 0.20, 0.12]), 0.04)
        skin = smoothMin(skin, capsule(p, [0, -0.8, -0.2], [0, -1.9, -0.35], 0.40, 0.48), 0.16)
        var best: (Float, Int) = (skin, 0)
        func add(_ d: Float, _ material: Int) { if d < best.0 { best = (d, material) } }
        // Lips
        let lipZ: Float = 0.765
        add(smoothMin(capsule(m, [0, -0.50, lipZ + 0.045], [s.mouthWidth, -0.525, lipZ - 0.085], 0.042, 0.012),
                      capsule(m, [0, -0.575, lipZ + 0.035], [s.mouthWidth * 0.92, -0.535, lipZ - 0.085], 0.050, 0.012), 0.012), 2)
        // Eyeball and lids
        let eye: SIMD3<Float> = [s.eyeSpacing, 0.10, 0.625]
        add(length(m - eye) - 0.125, 1)
        let lid = abs(length(m - eye) - 0.137) - 0.010
        let opening: Float = 0.052 * (1 - closed)
        // The almond-shaped opening between the lids
        let across = (m.x - eye.x) / 0.115
        let gap = opening * max(0, 1 - across * across)
        if abs(m.y - eye.y) > gap || m.z < eye.z { add(lid, 4) }
        // Brows and hair
        add(capsule(m, [0.15, s.browHeight + 0.085, 0.785], [0.46, s.browHeight + 0.10, 0.60], 0.032, 0.018), 3)
        let cap = max(ellipsoid(p - [0, 0.28, -0.16], [s.width + 0.08, 0.95, 0.93]), -(p.y - 0.68 + max(0, p.z - 0.1) * -0.25 + max(0, 0.3 - p.z) * 1.4))
        add(cap, 3)
        // Shoulders
        add(ellipsoid(p - [0, -2.45, -0.4], [1.9, 0.75, 0.7]), 5)
        return best
    }

    /// RGB floats, top row first.
    static func render(width: Int, height: Int, pose: HeadPose, shape: HeadShape = HeadShape(), distance: Float = 5.2, light: Float = 1) -> [SIMD3<Float>] {
        let cy = cos(pose.yaw), sy = sin(pose.yaw), cp = cos(pose.pitch), sp = sin(pose.pitch), cr = cos(pose.roll), sr = sin(pose.roll)
        // +yaw turns the nose toward image-right, +pitch looks down.
        let yaw = float3x3(rows: [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]])
        let pitch = float3x3(rows: [[1, 0, 0], [0, cp, -sp], [0, sp, cp]])
        let roll = float3x3(rows: [[cr, sr, 0], [-sr, cr, 0], [0, 0, 1]])
        let inverse = (roll * yaw * pitch).transpose
        let pivot: SIMD3<Float> = [0, -0.2, -0.2]
        @Sendable func toHead(_ p: SIMD3<Float>) -> SIMD3<Float> { inverse * (p - pivot) + pivot }
        var out = [SIMD3<Float>](repeating: .zero, count: width * height)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: height) { y in
                for x in 0..<width {
                    let u = (Float(x) + 0.5 - Float(width) / 2) / Float(height) * 2, v = -(Float(y) + 0.5 - Float(height) / 2) / Float(height) * 2
                    let origin: SIMD3<Float> = [0, 0, distance], ray = normalize(SIMD3<Float>(u * 0.42, v * 0.42, -1))
                    var t: Float = distance - 2.4, hit = -1
                    for _ in 0..<90 {
                        let (d, material) = scene(toHead(origin + ray * t), shape, pose.eyesClosed)
                        if d < 0.0012 { hit = material; break }
                        t += d * 0.8
                        if t > distance + 2.5 { break }
                    }
                    // A soft, slightly uneven wall
                    var color = SIMD3<Float>(0.46, 0.50, 0.54) * (0.85 + 0.12 * v + 0.06 * sin(u * 3))
                    if hit >= 0 {
                        let p = origin + ray * t, h = toHead(p), e: Float = 0.002
                        func d(_ q: SIMD3<Float>) -> Float { scene(toHead(q), shape, pose.eyesClosed).0 }
                        let n = normalize(SIMD3<Float>(d(p + [e, 0, 0]) - d(p - [e, 0, 0]), d(p + [0, e, 0]) - d(p - [0, e, 0]), d(p + [0, 0, e]) - d(p - [0, 0, e])))
                        var base = shape.skin
                        // Fine mottling, so skin has texture like a real picture.
                        base *= 1 + 0.035 * sin(h.x * 61 + sin(h.y * 47)) * sin(h.y * 53 + h.z * 31)
                        switch hit {
                        case 1:
                            let eye = SIMD3<Float>(shape.eyeSpacing * (h.x < 0 ? -1 : 1), 0.10, 0.625)
                            let r = length(SIMD2<Float>(h.x - eye.x, h.y - eye.y))
                            base = r < 0.022 ? [0.02, 0.02, 0.02] : r < 0.058 ? [0.24, 0.15, 0.09] : [0.90, 0.88, 0.86]
                        case 2: base = [0.66, 0.33, 0.31]
                        case 3: base = shape.hair
                        case 4:
                            // Lashes mark the edge of the upper lid, and the seam once it shuts.
                            let x = (abs(h.x) - shape.eyeSpacing) / 0.115
                            let edge = 0.10 + 0.052 * (1 - pose.eyesClosed) * max(0, 1 - x * x) - 0.020 * pose.eyesClosed * (1 - x * x)
                            base = abs(x) < 1 && abs(h.y - edge) < 0.012 ? [0.10, 0.07, 0.06] : shape.skin * 0.86
                        case 5: base = [0.20, 0.26, 0.38]
                        default: break
                        }
                        let key = max(0, dot(n, normalize(SIMD3<Float>(-0.35, 0.55, 0.85)))), fill = max(0, dot(n, normalize(SIMD3<Float>(0.8, 0.1, 0.5))))
                        // Cheap occlusion darkens sockets, nostrils and the lip line.
                        var occlusion: Float = 1
                        for i in 1...4 {
                            let step = Float(i) * 0.05
                            occlusion -= max(0, step - d(p + n * step)) * 1.9 / Float(i)
                        }
                        color = base * (0.26 + 0.72 * key + 0.20 * fill) * max(0.15, occlusion)
                        if hit == 1 {
                            let half = normalize(normalize(SIMD3<Float>(-0.35, 0.55, 0.85)) - ray)
                            color += SIMD3<Float>(repeating: pow(max(0, dot(n, half)), 220) * 0.8)
                        }
                    }
                    let shade = simd_clamp(color * light, .zero, .one)
                    out[y * width + x] = [pow(shade.x, 1 / 1.6), pow(shade.y, 1 / 1.6), pow(shade.z, 1 / 1.6)]
                }
            }
        }
        return out
    }

    /// The same pixel format the camera delivers.
    static func pixelBuffer(_ image: [SIMD3<Float>], width: Int, height: Int) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &made)
        let buffer = made!
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self), yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self), cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v * 255 + 0.5))) }
        for y in 0..<height { for x in 0..<width { yBase[y * yStride + x] = byte(luma(image[y * width + x])) } }
        for y in 0..<height / 2 {
            for x in 0..<width / 2 {
                let c = (image[2 * y * width + 2 * x] + image[2 * y * width + 2 * x + 1] + image[(2 * y + 1) * width + 2 * x] + image[(2 * y + 1) * width + 2 * x + 1]) / 4
                let l = luma(c)
                cBase[y * cStride + 2 * x] = byte((c.z - l) / 1.8556 + 0.5)
                cBase[y * cStride + 2 * x + 1] = byte((c.x - l) / 1.5748 + 0.5)
            }
        }
        return buffer
    }
}

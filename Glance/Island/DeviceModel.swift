import AppKit
import GlanceCore
import Metal
import SceneKit

/// Headphones in 3D for the moment they connect.
///
/// The shapes are formulas in this file, melted together into smooth surfaces, not
/// models made by anyone else. They are drawn once per connection into a short series of
/// small pictures, off the main thread. The notch then plays those like a flip book,
/// so nothing 3D runs while it is on screen.
enum DeviceModels {
    static let steps = 72, height = 84
    /// Two earbuds side by side need more width than headphones.
    nonisolated static func aspect(of model: IslandNotice.Model) -> CGFloat { model == .airPods || model == .airPodsPro ? 1.4 : 1 }
    /// Only while a notice needs them.
    private static var ready: [IslandNotice.Model: [CGImage]] = [:]

    static func pictures(of model: IslandNotice.Model) -> [CGImage]? { ready[model] }
    static func prepare(_ model: IslandNotice.Model) async { if ready[model] == nil { ready[model] = await ModelRenderer.turn(model, steps: steps, height: height) } }
    static func forget() { ready = [:] }
}

nonisolated enum ModelRenderer {
    /// One full turn, or `nil` without a graphics device.
    @concurrent static func turn(_ model: IslandNotice.Model, steps: Int, height: Int) async -> [CGImage]? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let scene = SCNScene(), subjects = parts(of: model), starts = subjects.map(\.eulerAngles.y)
        for part in subjects { scene.rootNode.addChildNode(part) }
        scene.lightingEnvironment.contents = studio()
        scene.lightingEnvironment.intensity = 1.05
        for (position, strength) in [(SCNVector3(-3, 4, 5), 430.0), (SCNVector3(4, 1, 3), 170), (SCNVector3(-4, 2, -4), 700), (SCNVector3(4, 3, -4), 700)] {
            let light = SCNNode()
            light.light = SCNLight()
            light.light?.type = .directional
            light.light?.intensity = strength
            light.position = position
            light.look(at: SCNVector3(0, 0, 0))
            scene.rootNode.addChildNode(light)
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 24
        let isOverEar = model == .airPodsMax || model == .beatsStudio
        camera.position = SCNVector3(0, 0.55, isOverEar ? 4.9 : 4.15)
        camera.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(camera)

        let renderer = SCNRenderer(device: device)
        renderer.scene = scene
        renderer.pointOfView = camera
        scene.background.contents = NSColor.clear
        let size = CGSize(width: (CGFloat(height) * DeviceModels.aspect(of: model)).rounded(), height: CGFloat(height))
        var pictures: [CGImage] = []
        for step in 0..<steps {
            // Two earbuds stay where they are, and each turns on its own.
            for (part, start) in zip(subjects, starts) { part.eulerAngles.y = start + CGFloat(step) / CGFloat(steps) * 2 * .pi }
            let picture = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
            guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            pictures.append(image)
        }
        return pictures
    }

    /// Something for the glossy surfaces to reflect: bright above, dark below, two soft lamps.
    private static func studio() -> CGImage? {
        guard let context = CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let sky = [CGColor(gray: 0.12, alpha: 1), CGColor(gray: 0.42, alpha: 1), CGColor(gray: 0.92, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: nil, colors: sky, locations: [0, 0.45, 1]) { context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 128), options: []) }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 40, y: 78, width: 46, height: 30))
        context.fill(CGRect(x: 160, y: 70, width: 26, height: 40))
        return context.makeImage()
    }

    // MARK: Shapes

    private typealias Point = SIMD3<Float>
    private typealias Shape = (Point) -> Float

    private static func ellipsoid(_ center: Point, _ radii: Point) -> Shape {
        { p in
            let q = p - center, a = simd_length(q / radii), b = simd_length(q / (radii * radii))
            return b < 1e-5 ? -radii.min() : a * (a - 1) / b
        }
    }

    private static func capsule(_ a: Point, _ b: Point, _ radius: Float, _ endRadius: Float? = nil) -> Shape {
        { p in
            let line = b - a, t = min(max(simd_dot(p - a, line) / simd_dot(line, line), 0), 1)
            return simd_length(p - a - line * t) - (radius + ((endRadius ?? radius) - radius) * t)
        }
    }

    private static func roundedBox(_ center: Point, _ half: Point, _ radius: Float) -> Shape {
        { p in
            let q = simd_abs(p - center) - half + radius
            return simd_length(simd_max(q, .zero)) + min(q.max(), 0) - radius
        }
    }

    /// The headband: part of a ring standing upright.
    private static func arc(_ radius: Float, _ thickness: SIMD2<Float>, above floor: Float) -> Shape {
        { p in
            let ring = SIMD2(simd_length(SIMD2(p.x, p.y)) - radius, p.z) / thickness
            return max((simd_length(ring) - 1) * thickness.min(), floor - p.y)
        }
    }

    /// Two shapes that flow into each other, like drops.
    private static func melt(_ a: @escaping Shape, _ b: @escaping Shape, _ softness: Float) -> Shape {
        { p in
            let x = a(p), y = b(p), h = min(max(0.5 + 0.5 * (y - x) / softness, 0), 1)
            return y + (x - y) * h - softness * h * (1 - h)
        }
    }

    private static func material(_ gray: CGFloat, roughness: CGFloat, metal: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(white: gray, alpha: 1)
        material.roughness.contents = NSNumber(value: Double(roughness))
        material.metalness.contents = NSNumber(value: Double(metal))
        return material
    }

    /// What turns, each around its own middle.
    private static func parts(of model: IslandNotice.Model) -> [SCNNode] {
        let white = material(0.94, roughness: 0.22), rubber = material(0.80, roughness: 0.65), black = material(0.03, roughness: 0.4), steel = material(0.82, roughness: 0.28, metal: 1)
        switch model {
        case .airPodsPro, .airPods:
            let isPro = model == .airPodsPro
            // One bud: the round part, the stem in front of it, and for Pro the soft tip.
            let head = isPro ? ellipsoid([0, 0.36, 0], [0.33, 0.30, 0.31]) : ellipsoid([0.03, 0.40, 0], [0.31, 0.27, 0.28])
            let nose = isPro ? ellipsoid([0.22, 0.40, 0], [0.24, 0.20, 0.20]) : ellipsoid([0.24, 0.42, 0], [0.24, 0.19, 0.19])
            let stem = isPro ? capsule([-0.20, 0.38, 0.02], [-0.26, -0.44, 0.02], 0.118, 0.105) : capsule([-0.16, 0.40, 0.02], [-0.22, -0.70, 0.02], 0.112, 0.098)
            var bud = [SCNNode(geometry: surface(melt(melt(head, nose, 0.12), stem, 0.15), low: [-0.6, -0.95, -0.5], high: [0.65, 0.85, 0.5], cells: 60, white))]
            if isPro { bud.append(SCNNode(geometry: surface(ellipsoid([0.47, 0.42, 0], [0.13, 0.215, 0.215]), low: [0.2, 0.1, -0.35], high: [0.75, 0.75, 0.35], cells: 26, rubber))) }
            // The dark openings, and the metal at the end of the stem.
            bud.append(SCNNode(geometry: surface(ellipsoid(isPro ? [-0.05, 0.60, 0.13] : [0.02, 0.60, 0.12], [0.16, 0.075, 0.10]), low: [-0.3, 0.42, -0.08], high: [0.3, 0.78, 0.34], cells: 22, black)))
            bud.append(SCNNode(geometry: surface(ellipsoid(isPro ? [-0.315, 0.22, 0.02] : [-0.27, 0.26, 0.02], [0.03, 0.10, 0.05]), low: [-0.42, 0.05, -0.1], high: [-0.2, 0.42, 0.14], cells: 18, black)))
            let end = isPro ? SIMD3<Float>(-0.262, -0.50, 0.02) : [-0.222, -0.765, 0.02]
            bud.append(SCNNode(geometry: surface(ellipsoid(end, [0.092, 0.055, 0.092]), low: end - 0.15, high: end + 0.15, cells: 18, steel)))
            let left = SCNNode()
            for part in bud {
                // Turns around its middle, not around the stem.
                part.position.x = -0.08
                left.addChildNode(part)
            }
            let right = left.clone()
            // Turned rather than mirrored, so that both tips start out pointing inwards.
            for (node, side, turn) in [(left, -0.62, -0.5), (right, 0.62, CGFloat.pi + 0.5)] as [(SCNNode, CGFloat, CGFloat)] {
                node.position = SCNVector3(side, isPro ? -0.08 : 0.08, 0)
                node.eulerAngles.y = turn
            }
            return [left, right]
        case .airPodsMax:
            var nodes: [SCNNode] = []
            let shell = material(0.86, roughness: 0.36, metal: 0.55), cushion = material(0.34, roughness: 0.95)
            for side in [Float(-1), 1] {
                nodes.append(SCNNode(geometry: surface(roundedBox([side * 0.72, -0.38, 0], [0.13, 0.40, 0.31], 0.125), low: [side * 0.72 - 0.25, -0.9, -0.45], high: [side * 0.72 + 0.25, 0.15, 0.45], cells: 44, shell)))
                nodes.append(SCNNode(geometry: surface(roundedBox([side * 0.55, -0.38, 0], [0.10, 0.36, 0.27], 0.095), low: [side * 0.55 - 0.2, -0.85, -0.4], high: [side * 0.55 + 0.2, 0.1, 0.4], cells: 36, cushion)))
                nodes.append(SCNNode(geometry: surface(capsule([side * 0.71, 0.0, 0], [side * 0.70, 0.34, 0], 0.035), low: [side * 0.7 - 0.1, -0.1, -0.1], high: [side * 0.7 + 0.1, 0.45, 0.1], cells: 26, steel)))
            }
            nodes.append(SCNNode(geometry: surface({ p in arc(0.70, [0.045, 0.13], above: 0)(p - [0, 0.24, 0]) }, low: [-0.85, 0.2, -0.2], high: [0.85, 1.05, 0.2], cells: 72, cushion)))
            return [together(nodes)]
        case .beatsStudio:
            var nodes: [SCNNode] = []
            // Lighter than the real ones, or they would vanish against the black notch.
            let shell = material(0.40, roughness: 0.28), cushion = material(0.24, roughness: 0.9), accent = SCNMaterial()
            accent.lightingModel = .physicallyBased
            accent.diffuse.contents = NSColor(red: 0.85, green: 0.07, blue: 0.12, alpha: 1)
            accent.roughness.contents = 0.4
            for side in [Float(-1), 1] {
                // Oval cups that go over into slim arms, in one piece with the band.
                let cup = ellipsoid([side * 0.70, -0.36, 0], [0.17, 0.42, 0.33]), arm = capsule([side * 0.73, -0.1, 0], [side * 0.70, 0.36, 0], 0.075, 0.06)
                nodes.append(SCNNode(geometry: surface(melt(cup, arm, 0.12), low: [side * 0.72 - 0.3, -0.9, -0.45], high: [side * 0.72 + 0.3, 0.5, 0.45], cells: 48, shell)))
                nodes.append(SCNNode(geometry: surface(ellipsoid([side * 0.54, -0.36, 0], [0.12, 0.38, 0.30]), low: [side * 0.54 - 0.2, -0.85, -0.4], high: [side * 0.54 + 0.2, 0.1, 0.4], cells: 34, cushion)))
                nodes.append(SCNNode(geometry: surface(ellipsoid([side * 0.862, -0.36, 0], [0.03, 0.11, 0.11]), low: [side * 0.862 - 0.06, -0.52, -0.16], high: [side * 0.862 + 0.06, -0.2, 0.16], cells: 24, accent)))
            }
            nodes.append(SCNNode(geometry: surface({ p in arc(0.70, [0.06, 0.12], above: 0)(p - [0, 0.30, 0]) }, low: [-0.85, 0.26, -0.2], high: [0.85, 1.12, 0.2], cells: 72, shell)))
            return [together(nodes)]
        }
    }

    private static func together(_ parts: [SCNNode]) -> SCNNode {
        let node = SCNNode()
        for part in parts { node.addChildNode(part) }
        node.position.y = -0.06
        // Ends up seen a little from the side.
        node.eulerAngles.y = 0.62
        return node
    }

    // MARK: From a formula to a surface

    /// "Surface nets": one corner in every cell the surface passes through, moved to where
    /// it passes, and a square across every edge it cuts.
    private static func surface(_ shape: Shape, low: Point, high: Point, cells: Int, _ material: SCNMaterial) -> SCNGeometry {
        let size = high - low, step = size.max() / Float(cells)
        let n = SIMD3<Int>(Int((size.x / step).rounded(.up)) + 1, Int((size.y / step).rounded(.up)) + 1, Int((size.z / step).rounded(.up)) + 1)
        func at(_ i: Int, _ j: Int, _ k: Int) -> Point { low + Point(Float(i), Float(j), Float(k)) * step }
        func index(_ i: Int, _ j: Int, _ k: Int) -> Int { i + n.x * (j + n.y * k) }
        var values = [Float](repeating: 0, count: n.x * n.y * n.z)
        for k in 0..<n.z { for j in 0..<n.y { for i in 0..<n.x { values[index(i, j, k)] = shape(at(i, j, k)) } } }

        var corners: [Point] = [], known = [Int32](repeating: -1, count: values.count), triangles: [Int32] = []
        let edges = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        for k in 0..<n.z - 1 { for j in 0..<n.y - 1 { for i in 0..<n.x - 1 {
            let v = (0..<8).map { values[index(i + $0 & 1, j + ($0 >> 1) & 1, k + $0 >> 2)] }
            var sum = Point.zero, count: Float = 0
            for (a, b) in edges where (v[a] < 0) != (v[b] < 0) {
                let t = v[a] / (v[a] - v[b])
                func corner(_ c: Int) -> Point { Point(Float(c & 1), Float((c >> 1) & 1), Float(c >> 2)) }
                sum += corner(a) + (corner(b) - corner(a)) * t
                count += 1
            }
            guard count > 0 else { continue }
            known[index(i, j, k)] = Int32(corners.count)
            corners.append(at(i, j, k) + sum / count * step)
        } } }
        for k in 1..<n.z - 1 { for j in 1..<n.y - 1 { for i in 1..<n.x - 1 {
            let here = values[index(i, j, k)] < 0
            for (next, around) in [
                (values[index(i + 1, j, k)], [index(i, j - 1, k - 1), index(i, j, k - 1), index(i, j, k), index(i, j - 1, k)]),
                (values[index(i, j + 1, k)], [index(i - 1, j, k - 1), index(i - 1, j, k), index(i, j, k), index(i, j, k - 1)]),
                (values[index(i, j, k + 1)], [index(i - 1, j - 1, k), index(i, j - 1, k), index(i, j, k), index(i - 1, j, k)]),
            ] where (next < 0) != here {
                let q = around.map { known[$0] }
                guard q.allSatisfy({ $0 >= 0 }) else { continue }
                triangles += here ? [q[0], q[1], q[2], q[0], q[2], q[3]] : [q[0], q[2], q[1], q[0], q[3], q[2]]
            }
        } } }
        // The steepest way out of the shape is where the surface faces.
        let e: Float = 0.004
        let normals = corners.map { p -> SCNVector3 in
            let g = Point(shape(p + [e, 0, 0]) - shape(p - [e, 0, 0]), shape(p + [0, e, 0]) - shape(p - [0, e, 0]), shape(p + [0, 0, e]) - shape(p - [0, 0, e]))
            return SCNVector3(simd_length(g) > 0 ? simd_normalize(g) : [0, 1, 0])
        }
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: corners.map { SCNVector3($0) }), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: triangles, primitiveType: .triangles)]
        )
        geometry.materials = [material]
        return geometry
    }
}

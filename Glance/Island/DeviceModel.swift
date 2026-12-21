import AppKit
import GlanceCore

/// Headphones turning once, for the moment they connect.
///
/// Each is a sheet of 72 small frames in Glance's resources, made from a short video by
/// `scripts/make-headphones.sh`. The notch plays them like a flip book, so nothing is
/// drawn while they turn. They are read when headphones connect and let go afterwards.
enum DeviceModels {
    nonisolated static let steps = 72, columns = 12
    /// Tools set this. The app finds them in its own resources: in a folder of their own when
    /// built by the scripts, and maybe beside everything else when built by Xcode.
    nonisolated(unsafe) static var folder: URL?
    private static var ready: [IslandNotice.Model: [CGImage]] = [:]

    private static func file(_ model: IslandNotice.Model) -> String {
        switch model {
        case .airPods: "airpods"
        case .airPodsPro: "airpods-pro"
        case .airPodsMax: "airpods-max"
        case .beatsStudio: "beats-studio"
        }
    }

    /// Width to height of one frame. Two earbuds side by side are wider than headphones.
    static func aspect(of model: IslandNotice.Model) -> CGFloat { ready[model].flatMap { $0.first.map { CGFloat($0.width) / CGFloat($0.height) } } ?? 1 }

    static func pictures(of model: IslandNotice.Model) -> [CGImage]? { ready[model] }

    static func prepare(_ model: IslandNotice.Model) async {
        let name = file(model)
        guard ready[model] == nil, let url = folder?.appending(path: "\(name).png")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Headphones") ?? Bundle.main.url(forResource: name, withExtension: "png") else { return }
        ready[model] = await cut(url)
    }

    static func forget() { ready = [:] }

    @concurrent private static func cut(_ url: URL) async -> [CGImage]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let sheet = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let rows = (steps + columns - 1) / columns, width = sheet.width / columns, height = sheet.height / rows
        guard width > 0, height > 0 else { return nil }
        let frames = (0..<steps).compactMap { i in sheet.cropping(to: CGRect(x: i % columns * width, y: i / columns * height, width: width, height: height)) }
        return frames.count == steps ? frames : nil
    }
}

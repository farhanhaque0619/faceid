// Turns the four turning-headphone videos into one sheet of small frames each, for the
// notch. The videos are on a black background, like the notch. Run by scripts/make-headphones.sh.
import AVFoundation
import AppKit

@main
enum MakeHeadphones {
    /// Frames per turn, how many in a row, and their height in pixels.
    static let frames = 72, columns = 12, height = 84
    static let names = ["airpods-pro", "airpods", "airpods-max", "beats-studio"]

    static func main() async throws {
        let videos = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory), output = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for name in names {
            let asset = AVURLAsset(url: videos.appending(path: "\(name).mp4")), reader = AVAssetImageGenerator(asset: asset)
            reader.appliesPreferredTrackTransform = true
            reader.requestedTimeToleranceBefore = .zero
            reader.requestedTimeToleranceAfter = .zero
            let length = try await asset.load(.duration).seconds
            var pictures: [CGImage] = []
            for i in 0..<frames { pictures.append(try await reader.image(at: CMTime(seconds: length * Double(i) / Double(frames), preferredTimescale: 6000)).image) }
            // The same crop for every frame, so nothing jumps.
            let box = pictures.map(content).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -6).intersection(CGRect(x: 0, y: 0, width: pictures[0].width, height: pictures[0].height))
            let width = Int((box.width / box.height * CGFloat(height)).rounded()), rows = (frames + columns - 1) / columns
            guard let sheet = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            sheet.interpolationQuality = .high
            sheet.setFillColor(CGColor(gray: 0, alpha: 1))
            sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
            for (i, picture) in pictures.enumerated() {
                guard let part = picture.cropping(to: box) else { continue }
                sheet.draw(part, in: CGRect(x: i % columns * width, y: (rows - 1 - i / columns) * height, width: width, height: height))
            }
            guard let image = sheet.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
            try png.write(to: output.appending(path: "\(name).png"))
            print("\(name): \(frames) frames of \(width) x \(height), \(png.count / 1024) KB")
        }
    }

    /// Where something other than black is, in pixels from the top left.
    static func content(_ image: CGImage) -> CGRect {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .null }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return .null }
        var low = (x: width, y: height), high = (x: -1, y: -1)
        for y in stride(from: 0, to: height, by: 2) { for x in stride(from: 0, to: width, by: 2) {
            let p = (y * width + x) * 4
            guard Int(data[p]) + Int(data[p + 1]) + Int(data[p + 2]) > 24 else { continue }
            (low.x, low.y, high.x, high.y) = (min(low.x, x), min(low.y, y), max(high.x, x), max(high.y, y))
        } }
        return high.x < 0 ? .null : CGRect(x: low.x, y: low.y, width: high.x - low.x + 2, height: high.y - low.y + 2)
    }
}

// Draws the app icon and writes AppIcon.iconset. Run by scripts/make-icon.sh.
import AppKit

func icon(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    // Drawn on Apple's 1024-point grid: an 824-point plate with a soft shadow.
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let plate = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
    NSColor.black.setFill()
    plate.fill()
    context.restoreGState()
    plate.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.33, green: 0.46, blue: 1, alpha: 1), NSColor(srgbRed: 0.55, green: 0.27, blue: 0.95, alpha: 1)])!
        .draw(in: plate.bounds, angle: -65)
    // The notch, opened to show the face.
    let island = NSBezierPath()
    island.move(to: CGPoint(x: 190, y: 930))
    island.curve(to: CGPoint(x: 246, y: 874), controlPoint1: CGPoint(x: 225, y: 930), controlPoint2: CGPoint(x: 246, y: 909))
    island.line(to: CGPoint(x: 246, y: 440))
    island.curve(to: CGPoint(x: 396, y: 290), controlPoint1: CGPoint(x: 246, y: 345), controlPoint2: CGPoint(x: 301, y: 290))
    island.line(to: CGPoint(x: 628, y: 290))
    island.curve(to: CGPoint(x: 778, y: 440), controlPoint1: CGPoint(x: 723, y: 290), controlPoint2: CGPoint(x: 778, y: 345))
    island.line(to: CGPoint(x: 778, y: 874))
    island.curve(to: CGPoint(x: 834, y: 930), controlPoint1: CGPoint(x: 778, y: 909), controlPoint2: CGPoint(x: 799, y: 930))
    island.close()
    NSColor.black.setFill()
    island.fill()
    let center = CGPoint(x: 512, y: 560), radius: CGFloat = 178
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true)
        path.lineWidth = 26
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }
    arc(90, -270, NSColor(white: 1, alpha: 0.2))
    arc(90, -160, .white)
    NSColor.white.setFill()
    for x in [454.0, 570.0] { NSBezierPath(roundedRect: CGRect(x: x - 19, y: 562, width: 38, height: 78), xRadius: 19, yRadius: 19).fill() }
    let mouth = NSBezierPath()
    mouth.move(to: CGPoint(x: 456, y: 500))
    mouth.curve(to: CGPoint(x: 568, y: 500), controlPoint1: CGPoint(x: 484, y: 462), controlPoint2: CGPoint(x: 540, y: 462))
    mouth.lineWidth = 24
    mouth.lineCapStyle = .round
    NSColor.white.setStroke()
    mouth.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try icon(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try icon(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}

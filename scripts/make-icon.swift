import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Support/AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let sizes = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, pixels) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(size: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: out.appendingPathComponent(name))
}

func draw(size: CGFloat) {
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()

    let tile = NSBezierPath(
        roundedRect: NSRect(x: 0, y: 0, width: size, height: size),
        xRadius: size * 0.223,
        yRadius: size * 0.223
    )
    NSColor(srgbRed: 0.06, green: 0.06, blue: 0.065, alpha: 1).setFill()
    tile.fill()

    let center = NSPoint(x: size * 0.44, y: size * 0.50)
    let radius = size * 0.25
    let stroke = size * 0.13
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: radius, startAngle: 42, endAngle: 318, clockwise: false)
    arc.lineWidth = stroke
    arc.lineCapStyle = .butt
    NSColor.white.setStroke()
    arc.stroke()

    let barY = center.y - stroke / 2
    let barX = center.x - radius + stroke * 0.35
    let bar = NSBezierPath(rect: NSRect(x: barX, y: barY, width: size * 0.46, height: stroke))
    NSColor.white.setFill()
    bar.fill()
    let cap = NSBezierPath(rect: NSRect(x: barX + size * 0.30, y: barY, width: size * 0.16, height: stroke))
    NSColor(srgbRed: 0.769, green: 0.286, blue: 0.114, alpha: 1).setFill()
    cap.fill()
}

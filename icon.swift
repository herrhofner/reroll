// Draws the iconset for AppIcon.icns: swift icon.swift <folder>. Same shape as the menu bar symbol in Bubble.swift.
import AppKit

func draw(_ px: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(deviceRed: r, green: g, blue: b, alpha: a) }
    let green = color(0.07, 0.95, 0.55)

    // Tile on Apple's grid: 824 of 1024
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * CGFloat(px) / 1024
    shadow.shadowOffset = NSSize(width: 0, height: -10 * CGFloat(px) / 1024)
    shadow.set()
    NSColor.black.setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    NSGradient(starting: color(0.02, 0.02, 0.03), ending: color(0.15, 0.16, 0.18))!.draw(in: tile.bounds, angle: 90)
    // green glow behind the radio waves
    NSGradient(starting: green.withAlphaComponent(0.34), ending: green.withAlphaComponent(0))!
        .draw(fromCenter: NSPoint(x: 512, y: 500), radius: 0, toCenter: NSPoint(x: 512, y: 500), radius: 400)
    NSGraphicsContext.restoreGraphicsState()

    green.setStroke()
    for radius in [112.0, 236.0] {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: 512, y: 498), radius: radius, startAngle: 42, endAngle: 138)
        arc.lineWidth = 58
        arc.lineCapStyle = .round
        arc.stroke()
    }
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 232, y: 270, width: 560, height: 228), xRadius: 84, yRadius: 84).fill()
    color(0.03, 0.03, 0.04).setFill()
    NSBezierPath(ovalIn: NSRect(x: 638, y: 345, width: 78, height: 78)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

let iconset = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

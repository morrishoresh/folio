import AppKit

// Usage: icon-renderer <output.iconset> [preview.png]
// Draws Folio's app icon: fanned photo prints on a rounded square.

/// Draws in a 1024-unit square scaled to `side` pixels.
func drawAppIcon(side: CGFloat) {
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.saveGState()
    ctx.scaleBy(x: side / 1024, y: side / 1024)

    // Background tile, inset per the macOS icon grid (824 of 1024).
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    tileShadow.shadowBlurRadius = 20
    tileShadow.shadowOffset = NSSize(width: 0, height: -10)
    tileShadow.set()
    NSColor.black.setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(red: 0.13, green: 0.47, blue: 0.55, alpha: 1),
                        NSColor(red: 0.20, green: 0.20, blue: 0.45, alpha: 1)])!
        .draw(in: tilePath, angle: -60)

    // Back prints, then the front one.
    drawPrint(center: NSPoint(x: 470, y: 535), angle: 14, size: NSSize(width: 470, height: 380), photo: false)
    drawPrint(center: NSPoint(x: 540, y: 520), angle: -9, size: NSSize(width: 470, height: 380), photo: false)
    drawPrint(center: NSPoint(x: 512, y: 480), angle: 3, size: NSSize(width: 500, height: 400), photo: true)
    ctx.restoreGState()
}

func drawPrint(center: NSPoint, angle: CGFloat, size: NSSize, photo: Bool) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: center.x, yBy: center.y)
    t.rotate(byDegrees: angle)
    t.concat()

    let frame = NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    NSColor(white: photo ? 0.98 : 0.90, alpha: 1).setFill()
    NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
    NSGraphicsContext.restoreGraphicsState()

    let border: CGFloat = 26
    let image = frame.insetBy(dx: border, dy: border)
    if photo {
        drawLandscape(in: image)
    } else {
        NSColor(white: 0.78, alpha: 1).setFill()
        NSBezierPath(rect: image).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

func drawLandscape(in r: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: r).addClip()

    NSGradient(colors: [NSColor(red: 1.00, green: 0.78, blue: 0.48, alpha: 1),
                        NSColor(red: 0.42, green: 0.70, blue: 0.95, alpha: 1)])!
        .draw(in: r, angle: 90)

    NSColor(red: 1.0, green: 0.93, blue: 0.62, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: r.minX + r.width * 0.64, y: r.minY + r.height * 0.56,
                                width: r.width * 0.17, height: r.width * 0.17)).fill()

    func mountain(_ points: [(CGFloat, CGFloat)], _ color: NSColor) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX, y: r.minY))
        for (x, y) in points { p.line(to: NSPoint(x: r.minX + r.width * x, y: r.minY + r.height * y)) }
        p.line(to: NSPoint(x: r.maxX, y: r.minY))
        p.close()
        color.setFill()
        p.fill()
    }
    mountain([(0, 0.35), (0.30, 0.72), (0.52, 0.42), (0.70, 0.58), (1, 0.30)],
             NSColor(red: 0.27, green: 0.45, blue: 0.62, alpha: 1))
    mountain([(0, 0.18), (0.22, 0.40), (0.45, 0.22), (0.78, 0.46), (1, 0.24)],
             NSColor(red: 0.16, green: 0.42, blue: 0.36, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
}

func renderPNG(pixels: Int, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawAppIcon(side: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: icon-renderer <output.iconset> [preview.png]\n".data(using: .utf8)!)
    exit(2)
}
let out = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try renderPNG(pixels: points * factor, to: out.appendingPathComponent(name))
    }
}
if args.count >= 3 { try renderPNG(pixels: 1024, to: URL(fileURLWithPath: args[2])) }

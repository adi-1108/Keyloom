import AppKit

// Draw a single continuous command-key motif at each native scale.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let size = base * factor
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let scale = CGFloat(size) / 1024
        context.cgContext.scaleBy(x: scale, y: scale)
        let tile = NSBezierPath(
            roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
        NSGradient(colors: [
            NSColor(srgbRed: 0.56, green: 0.50, blue: 1, alpha: 1),
            NSColor(srgbRed: 0.39, green: 0.31, blue: 0.88, alpha: 1),
            NSColor(srgbRed: 0.26, green: 0.19, blue: 0.72, alpha: 1),
        ])!.draw(in: tile, angle: -58)
        NSColor.white.withAlphaComponent(0.30).setStroke()
        tile.lineWidth = 5
        tile.stroke()
        let motif = NSBezierPath()
        motif.move(to: NSPoint(x: 416, y: 701))
        for i in [0, 2] {
            func rotated(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                var p = NSPoint(x: x, y: y)
                for _ in 0..<i { p = NSPoint(x: 1024 - p.y, y: p.x) }
                return p
            }
            motif.curve(to: rotated(323, 794), controlPoint1: rotated(416, 752), controlPoint2: rotated(374, 794))
            motif.curve(to: rotated(230, 701), controlPoint1: rotated(272, 794), controlPoint2: rotated(230, 752))
            motif.curve(to: rotated(323, 608), controlPoint1: rotated(230, 650), controlPoint2: rotated(272, 608))
            motif.line(to: rotated(701, 608))
            motif.curve(to: rotated(794, 701), controlPoint1: rotated(752, 608), controlPoint2: rotated(794, 650))
            motif.curve(to: rotated(701, 794), controlPoint1: rotated(794, 752), controlPoint2: rotated(752, 794))
            motif.curve(to: rotated(608, 701), controlPoint1: rotated(650, 794), controlPoint2: rotated(608, 752))
            motif.line(to: rotated(608, 323))
        }
        motif.lineWidth = size < 48 ? 79 : 71
        motif.lineCapStyle = .round
        NSColor.white.setStroke()
        motif.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = factor == 2 ? "@2x" : ""
        let name = "icon_\(base)x\(base)\(suffix).png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}

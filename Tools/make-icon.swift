// Generates Resources/AppIcon.icns: amber-to-ember squircle with a white bolt.
// Usage: swiftc Tools/make-icon.swift -o /tmp/make-icon && /tmp/make-icon Resources/AppIcon.icns
import AppKit

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.0977
    let r = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let body = NSBezierPath(roundedRect: r, xRadius: r.width * 0.2237, yRadius: r.width * 0.2237)
    NSGradient(colors: [NSColor(red: 1.0, green: 0.72, blue: 0.14, alpha: 1), NSColor(red: 0.91, green: 0.27, blue: 0.16, alpha: 1)])!
        .draw(in: body, angle: -55)

    let size = r.width * 0.56
    let ox = r.midX - size / 2, oy = r.midY - size / 2
    let pts: [(CGFloat, CGFloat)] = [(13.5, 1.5), (4, 13.5), (10.2, 13.5), (9, 22.5), (19, 10), (12.7, 10)]
    let bolt = NSBezierPath()
    for (i, p) in pts.enumerated() {
        let pt = NSPoint(x: ox + p.0 / 24 * size, y: oy + (24 - p.1) / 24 * size)
        i == 0 ? bolt.move(to: pt) : bolt.line(to: pt)
    }
    bolt.close()
    bolt.lineJoinStyle = .round
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.03
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.white.setFill()
    bolt.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
let dir = NSTemporaryDirectory() + "AppIcon.iconset"
try? FileManager.default.removeItem(atPath: dir)
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
// Two sizes (128 and 256 px) are enough for Launchpad and keep the file tiny.
for (name, px) in [("icon_128x128", 128), ("icon_128x128@2x", 256)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", dir, "-o", out]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(out)" : "iconutil failed")

// Renders the SnapBar app icon: one yellow chisel swipe on a graphite squircle
// (Big Sur grid). Same geometry as docs/favicon.svg, on a 512 grid.
// Usage: swift make-icon.swift <output.iconset>
import AppKit

let args = CommandLine.arguments
guard args.count == 2 else {
    fputs("usage: swift make-icon.swift <output.iconset>\n", stderr)
    exit(1)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let graphite = NSColor(deviceRed: 0x1B / 255.0, green: 0x1B / 255.0, blue: 0x1B / 255.0, alpha: 1)
let chisel = NSColor(deviceRed: 0xFF / 255.0, green: 0xD4 / 255.0, blue: 0x00 / 255.0, alpha: 1)

/// The swipe on the 512 grid, top-left origin: slanted left end (found), square right end (hidden).
let swipe: [(CGFloat, CGFloat)] = [(192, 212), (408, 212), (408, 300), (104, 300)]

func renderIcon(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixels)
    let k = s / 512
    // macOS icon grid: 10% margins, 22.5% corner radius
    let rect = NSRect(x: 51.2 * k, y: 51.2 * k, width: 409.6 * k, height: 409.6 * k)
    let radius = rect.width * 0.225
    graphite.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()

    // 8% white edge, inside the squircle, so it holds on dark wallpapers and the dark Dock
    let lw = max(1, s / 512)
    let edge = NSBezierPath(roundedRect: rect.insetBy(dx: lw / 2, dy: lw / 2), xRadius: radius - lw / 2, yRadius: radius - lw / 2)
    NSColor(deviceWhite: 1, alpha: 0.08).setStroke()
    edge.lineWidth = lw
    edge.stroke()

    let p = NSBezierPath()
    for (i, (x, y)) in swipe.enumerated() {
        let pt = NSPoint(x: x * k, y: s - y * k)
        if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
    }
    p.close()
    chisel.setFill()
    p.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for entry in entries {
    let rep = renderIcon(pixels: entry.pixels)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: outDir.appendingPathComponent("\(entry.name).png"))
}
print("iconset written to \(outDir.path)")

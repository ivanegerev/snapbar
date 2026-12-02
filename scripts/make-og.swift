// Renders the 1200×630 Open Graph card for the website: the hero capture in its
// redacted state, with the wordmark. The boxes come from `scripts/snapshots.sh detect`.
// Usage: swift make-og.swift <hero.png> <boxes.json> <output.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 4 else {
    fputs("usage: swift make-og.swift <hero.png> <boxes.json> <output.png>\n", stderr)
    exit(1)
}
guard let hero = NSImage(contentsOf: URL(fileURLWithPath: args[1])),
      let heroRep = hero.representations.first, heroRep.pixelsWide > 0
else {
    fputs("can't read \(args[1])\n", stderr)
    exit(1)
}
/// Same shape `snapshots.sh detect` prints: percentages of the image, top-left origin.
struct Box: Decodable { let x, y, w, h: CGFloat }
struct Detected: Decodable { let items: [Box] }
let boxes = try JSONDecoder().decode(Detected.self, from: Data(contentsOf: URL(fileURLWithPath: args[2]))).items
let out = URL(fileURLWithPath: args[3])

// Site light tokens (BRAND.md): background, text, logo dot, bar.
let background = NSColor(deviceWhite: 1, alpha: 1)
let text = NSColor(deviceRed: 0x1D / 255.0, green: 0x1D / 255.0, blue: 0x1F / 255.0, alpha: 1)
let logoDot = NSColor(deviceRed: 0xFF / 255.0, green: 0x38 / 255.0, blue: 0x3C / 255.0, alpha: 1)
let bar = NSColor(deviceWhite: 0, alpha: 1)

let W = 1200, H = 630
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

background.setFill()
NSRect(x: 0, y: 0, width: W, height: H).fill()

// Wordmark: the mark (menu bar icon geometry, 14 in 18) and "SnapBar" in the system font.
let margin: CGFloat = 56
let markSize: CGFloat = 44
let k = markSize / 18
let markOrigin = NSPoint(x: margin, y: CGFloat(H) - margin - markSize)
let frame = NSRect(x: markOrigin.x + 2 * k, y: markOrigin.y + 2 * k, width: 14 * k, height: 14 * k)
let arm = 3.8 * k
text.setStroke()
for (a, c, b) in [
    (NSPoint(x: frame.minX, y: frame.maxY - arm), NSPoint(x: frame.minX, y: frame.maxY), NSPoint(x: frame.minX + arm, y: frame.maxY)),
    (NSPoint(x: frame.maxX - arm, y: frame.maxY), NSPoint(x: frame.maxX, y: frame.maxY), NSPoint(x: frame.maxX, y: frame.maxY - arm)),
    (NSPoint(x: frame.maxX, y: frame.minY + arm), NSPoint(x: frame.maxX, y: frame.minY), NSPoint(x: frame.maxX - arm, y: frame.minY)),
    (NSPoint(x: frame.minX + arm, y: frame.minY), NSPoint(x: frame.minX, y: frame.minY), NSPoint(x: frame.minX, y: frame.minY + arm)),
] {
    let p = NSBezierPath()
    p.move(to: a); p.line(to: c); p.line(to: b)
    p.lineWidth = 1.6 * k
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    p.stroke()
}
logoDot.setFill()
let r = 2.2 * k
NSBezierPath(ovalIn: NSRect(x: frame.midX - r, y: frame.midY - r, width: r * 2, height: r * 2)).fill()

let wordmark = NSAttributedString(string: "SnapBar", attributes: [
    .font: NSFont.systemFont(ofSize: 40, weight: .semibold), .foregroundColor: text,
])
let wordSize = wordmark.size()
wordmark.draw(at: NSPoint(x: markOrigin.x + markSize + 14, y: markOrigin.y + (markSize - wordSize.height) / 2))

// The hero capture, fitted below the wordmark at its pixel aspect ratio.
let area = NSRect(x: margin, y: 28, width: CGFloat(W) - margin * 2, height: markOrigin.y - 28 - 28)
let px = NSSize(width: heroRep.pixelsWide, height: heroRep.pixelsHigh)
let scale = min(area.width / px.width, area.height / px.height)
let image = NSRect(x: area.midX - px.width * scale / 2, y: area.midY - px.height * scale / 2,
                   width: px.width * scale, height: px.height * scale)
// The hero has no window shadow, so the white window needs an edge on the white card, as on the
// site (index.html .hero img); a little stronger, since share previews shrink the card.
NSGraphicsContext.saveGraphicsState()
let edge = NSShadow()
edge.shadowColor = NSColor(deviceWhite: 0, alpha: 0.5)
edge.shadowBlurRadius = 1.5
edge.shadowOffset = .zero
edge.set()
hero.draw(in: image, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

// Bars padded the way the app's Redact pads them: 20% of the box height vertically,
// half of it horizontally, clamped to the image.
bar.setFill()
for box in boxes {
    let h = box.h / 100 * image.height
    let rect = NSRect(x: image.minX + box.x / 100 * image.width,
                      y: image.maxY - (box.y + box.h) / 100 * image.height,
                      width: box.w / 100 * image.width, height: h)
        .insetBy(dx: -h / 2, dy: -h * 0.2)
        .intersection(image)
    rect.fill()
}

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: out)
print("og card written to \(out.path)")

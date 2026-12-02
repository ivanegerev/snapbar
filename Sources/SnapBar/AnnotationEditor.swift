import SwiftUI
import AppKit
import Combine
import CoreImage

// MARK: - Model

enum AnnoTool: String, CaseIterable, Identifiable {
    case select, arrow, rect, text, highlight, redact, step, crop, line, ellipse, freehand, pixelate

    var id: String { rawValue }

    /// The toolbar's segmented control, left to right; the rest live under More Tools.
    static let segmented: [AnnoTool] = [.select, .arrow, .rect, .text, .highlight, .redact, .step, .crop]
    static let more: [AnnoTool] = [.line, .ellipse, .freehand, .pixelate]

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .highlight: return "highlighter"
        case .freehand: return "scribble"
        case .text: return "textformat"
        case .step: return "1.circle"
        case .redact: return "rectangle.fill"
        case .pixelate: return "checkerboard.rectangle"
        case .crop: return "crop"
        }
    }

    var name: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .highlight: return "Highlight"
        case .freehand: return "Draw"
        case .text: return "Text"
        case .step: return "Step"
        case .redact: return "Redact"
        case .pixelate: return "Pixelate"
        case .crop: return "Crop"
        }
    }

    /// Typed with no modifiers while the editor is key.
    var key: String {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rect: return "r"
        case .ellipse: return "o"
        case .highlight: return "h"
        case .freehand: return "p"
        case .text: return "t"
        case .step: return "n"
        case .redact: return "b"
        case .pixelate: return "x"
        case .crop: return "c"
        }
    }

    var isProFeature: Bool { self == .pixelate }

    /// Bars are always black and pixelation has no colour, so Color and Stroke leave them alone.
    var isStyled: Bool { self != .redact && self != .pixelate }
}

/// A drag point on the selection: eight around a box, one at each end of a line.
enum Handle {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, start, end

    static let box: [Handle] = [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]

    /// Where a box handle sits, as a fraction of the box's width and height.
    private var unit: CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 0)
        case .top: return CGPoint(x: 0.5, y: 0)
        case .topRight: return CGPoint(x: 1, y: 0)
        case .right: return CGPoint(x: 1, y: 0.5)
        case .bottomRight: return CGPoint(x: 1, y: 1)
        case .bottom: return CGPoint(x: 0.5, y: 1)
        case .bottomLeft: return CGPoint(x: 0, y: 1)
        case .left: return CGPoint(x: 0, y: 0.5)
        case .start, .end: return CGPoint(x: 0.5, y: 0.5)
        }
    }

    func position(on r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + unit.x * r.width, y: r.minY + unit.y * r.height)
    }

    /// `r` with this handle's edges moved to `p`. Dragging past the opposite edge flips the box.
    func resize(_ r: CGRect, to p: CGPoint) -> CGRect {
        let x0 = unit.x == 0 ? p.x : r.minX, x1 = unit.x == 1 ? p.x : r.maxX
        let y0 = unit.y == 0 ? p.y : r.minY, y1 = unit.y == 1 ? p.y : r.maxY
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }
}

/// One drawn element. Coordinates are in image point space, top-left origin
/// (matching SwiftUI), converted to bottom-left only at final AppKit render.
struct Annotation: Identifiable, Equatable {
    let id = UUID()
    var tool: AnnoTool
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []
    var color: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var text: String = ""
    var number: Int = 0

    var rect: CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    var fontSize: CGFloat { max(14, lineWidth * 6) }
    var stepRadius: CGFloat { 12 + lineWidth * 2 }

    /// The text as drawn, measured, with its top-left at `start`.
    var textBounds: CGRect {
        let size = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: fontSize)]).size()
        return CGRect(origin: start, size: size)
    }

    /// What the selection outline wraps.
    var bounds: CGRect {
        switch tool {
        case .text:
            return textBounds
        case .step:
            return CGRect(x: start.x - stepRadius, y: start.y - stepRadius, width: stepRadius * 2, height: stepRadius * 2)
        case .freehand, .highlight:
            let half = (tool == .highlight ? lineWidth * 5 : lineWidth) / 2
            let xs = points.map(\.x), ys = points.map(\.y)
            let minX = xs.min() ?? start.x, minY = ys.min() ?? start.y
            return CGRect(x: minX, y: minY, width: (xs.max() ?? minX) - minX, height: (ys.max() ?? minY) - minY)
                .insetBy(dx: -half, dy: -half)
        default:
            return rect
        }
    }

    /// Box tools get 8 handles, line and arrow 2; text, steps and drawings only move.
    var handles: [Handle] {
        switch tool {
        case .rect, .ellipse, .redact, .pixelate: return Handle.box
        case .line, .arrow: return [.start, .end]
        default: return []
        }
    }

    func position(of handle: Handle) -> CGPoint {
        switch handle {
        case .start: return start
        case .end: return end
        default: return handle.position(on: rect)
        }
    }

    func handle(at p: CGPoint, slop: CGFloat = 6) -> Handle? {
        handles.first { position(of: $0).distance(to: p) <= slop }
    }

    /// Whether `p` lands on this annotation. `slop` is the 6pt reach, in image points.
    func contains(_ p: CGPoint, slop: CGFloat = 6) -> Bool {
        switch tool {
        case .rect, .ellipse, .redact, .pixelate:
            return rect.insetBy(dx: -slop, dy: -slop).contains(p)
        case .line, .arrow:
            return p.distance(toSegment: start, end) <= max(slop, lineWidth)
        case .freehand, .highlight:
            let reach = tool == .highlight ? lineWidth * 2.5 : max(slop, lineWidth)
            let path = points.count == 1 ? points + points : points
            return zip(path, path.dropFirst()).contains { p.distance(toSegment: $0, $1) <= reach }
        case .text:
            return textBounds.contains(p)
        case .step:
            return start.distance(to: p) <= stepRadius
        case .select, .crop:
            return false
        }
    }

    mutating func move(by dx: CGFloat, _ dy: CGFloat) {
        start = CGPoint(x: start.x + dx, y: start.y + dy)
        end = CGPoint(x: end.x + dx, y: end.y + dy)
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    mutating func drag(_ handle: Handle, to p: CGPoint) {
        switch handle {
        case .start: start = p
        case .end: end = p
        default:
            let r = handle.resize(rect, to: p)
            start = r.origin
            end = CGPoint(x: r.maxX, y: r.maxY)
        }
    }
}

private extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(p.x - x, p.y - y) }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length2 = dx * dx + dy * dy
        let t = length2 == 0 ? 0 : max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / length2))
        return distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }
}

private extension CGRect {
    func scaled(_ s: CGFloat) -> CGRect { CGRect(x: minX * s, y: minY * s, width: width * s, height: height * s) }
}

struct BackgroundPreset: Identifiable {
    let id: Int
    let name: String
    let colors: [NSColor]

    static let all: [BackgroundPreset] = [
        .init(id: 0, name: "Light", colors: [rgb(0xF5F5F7), rgb(0xE5E5EA)]),
        .init(id: 1, name: "Dark", colors: [rgb(0x3A3A3C), rgb(0x1C1C1E)]),
        .init(id: 2, name: "Sky", colors: [rgb(0xDCEBFA), rgb(0xB9D5F0)]),
        .init(id: 3, name: "Sage", colors: [rgb(0xE3EEE5), rgb(0xC4D9C9)]),
    ]

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    var swiftUIColors: [Color] { colors.map { Color(nsColor: $0) } }
}

final class EditorModel: ObservableObject {
    /// The file Save writes to; Save As and the HEIC/PDF/GIF → .png save move it.
    @Published private(set) var url: URL
    let image: NSImage
    let imageSize: CGSize
    lazy var pixelatedImage: NSImage? = Self.pixelate(image)

    @Published var annotations: [Annotation] = []
    @Published var current: Annotation?
    @Published var tool: AnnoTool = .arrow
    /// For new drawing. Color and Stroke also apply them to the selection; selecting copies them back.
    @Published var color: NSColor = .systemRed
    @Published var lineWidth: CGFloat = 4
    @Published var stepCounter = 1
    @Published private(set) var selectedID: UUID?

    @Published var beautifyOn = false
    @Published var backgroundIndex = 0
    @Published var padding: CGFloat = 56
    @Published var cornerRadius: CGFloat = 14

    /// Non-destructive crop, applied at render time. nil = full image.
    @Published var cropRect: CGRect?

    // In-progress text annotation being typed.
    @Published var pendingTextAt: CGPoint?
    @Published var textInput = ""
    /// The text annotation being retyped after a double-click; the canvas hides it meanwhile.
    @Published private(set) var editingTextID: UUID?

    /// nil = fit to window; otherwise an absolute zoom factor (1 = 100%).
    @Published var zoomFactor: CGFloat?
    @Published var fittedScale: CGFloat = 1

    /// Where the index found private info, as padded bar rects in image points.
    @Published private(set) var privateRects: [CGRect] = []
    /// The pointer is over Redact N: the canvas shows what it will cover in found-yellow.
    @Published var previewingPrivate = false
    /// Bars playing the found → bar motion; the canvas leaves them to the motion until it ends.
    @Published private(set) var landingBars: [Annotation] = []

    /// The window's, so ⌘Z and ⌘⇧Z reach it; nil when redacting without a window.
    var undoManager: UndoManager?
    /// What `url` holds; isDirty compares against it, so undoing back to it clears the dot.
    @Published private var savedSnapshot: Snapshot?
    /// The selection a run of color picks applies to, so the run is one undo step.
    private var colorUndoTarget: UUID?

    private enum Drag {
        case draw
        case move(Annotation, from: CGPoint)
        case resize(Annotation, Handle)
        case crop(CGRect, Handle)
    }
    private var drag: Drag?
    private var dragBefore: Snapshot?

    init?(url: URL) {
        guard let image = NSImage(contentsOf: url), image.size.width > 0 else { return nil }
        self.url = url
        self.image = image
        self.imageSize = image.size
        savedSnapshot = snapshot
    }

    var fontSize: CGFloat { max(14, lineWidth * 6) }
    var selected: Annotation? { annotations.first { $0.id == selectedID } }
    private var selectedIndex: Int? { annotations.firstIndex { $0.id == selectedID } }

    // MARK: Undo

    /// Everything undo restores.
    struct Snapshot: Equatable {
        var annotations: [Annotation]
        var cropRect: CGRect?
        var beautifyOn: Bool
        var backgroundIndex: Int
        var padding: CGFloat
        var cornerRadius: CGFloat
        var stepCounter: Int
    }

    var snapshot: Snapshot {
        get {
            Snapshot(annotations: annotations, cropRect: cropRect, beautifyOn: beautifyOn, backgroundIndex: backgroundIndex,
                     padding: padding, cornerRadius: cornerRadius, stepCounter: stepCounter)
        }
        set {
            annotations = newValue.annotations
            cropRect = newValue.cropRect
            beautifyOn = newValue.beautifyOn
            backgroundIndex = newValue.backgroundIndex
            padding = newValue.padding
            cornerRadius = newValue.cornerRadius
            stepCounter = newValue.stepCounter
        }
    }

    /// Markup that is not in `url` yet; the window asks before closing over it.
    var isDirty: Bool { snapshot != savedSnapshot }

    /// Call before a change, or after it with the state from before. Undo restores that state and
    /// registers the one it replaced, which is what Redo replays.
    func registerUndo(_ name: String, from before: Snapshot? = nil) {
        colorUndoTarget = nil
        guard let undoManager, before != snapshot else { return }
        let restore = before ?? snapshot
        undoManager.registerUndo(withTarget: self) { model in
            model.registerUndo(name)
            model.snapshot = restore
            model.landingBars = []
        }
        undoManager.setActionName(name)
    }

    // MARK: Selection and editing

    /// Selecting shows the annotation's colour and stroke in the toolbar.
    func select(_ a: Annotation?) {
        selectedID = a?.id
        colorUndoTarget = nil
        guard let a, a.tool.isStyled else { return }
        color = a.color
        lineWidth = a.lineWidth
    }

    /// Bars go last so nothing drawn after them, pixelation included, can show what they cover.
    var drawOrder: [Annotation] {
        annotations.filter { $0.tool != .redact } + annotations.filter { $0.tool == .redact }
    }

    /// Topmost first, as drawn.
    func annotation(at p: CGPoint, slop: CGFloat = 6) -> Annotation? {
        drawOrder.last { $0.contains(p, slop: slop) }
    }

    func setColor(_ newColor: NSColor) {
        color = newColor
        guard let i = selectedIndex, annotations[i].tool.isStyled, annotations[i].color != newColor else { return }
        let id = annotations[i].id
        if colorUndoTarget != id { registerUndo("Color") }
        annotations[i].color = newColor
        colorUndoTarget = id
    }

    func setLineWidth(_ width: CGFloat) {
        lineWidth = width
        guard let i = selectedIndex, annotations[i].tool.isStyled, annotations[i].lineWidth != width else { return }
        registerUndo("Stroke")
        annotations[i].lineWidth = width
    }

    func deleteSelection() {
        guard let i = selectedIndex else { return }
        registerUndo("Delete")
        annotations.remove(at: i)
        selectedID = nil
    }

    func clearCrop() {
        guard cropRect != nil else { return }
        registerUndo("Clear Crop")
        cropRect = nil
    }

    func commitPendingText() {
        defer { pendingTextAt = nil; textInput = ""; editingTextID = nil }
        guard let at = pendingTextAt else { return }
        let blank = textInput.trimmingCharacters(in: .whitespaces).isEmpty
        if let i = annotations.firstIndex(where: { $0.id == editingTextID }) {
            guard annotations[i].text != textInput else { return }
            registerUndo("Text")
            if blank { annotations.remove(at: i) } else { annotations[i].text = textInput }
            return
        }
        guard !blank else { return }
        registerUndo("Text")
        var a = Annotation(tool: .text, start: at, end: at, color: color, lineWidth: lineWidth)
        a.text = textInput
        annotations.append(a)
        select(a)
    }

    /// Esc: drops what's being typed; retyped text keeps its old words.
    func cancelPendingText() {
        pendingTextAt = nil
        textInput = ""
        editingTextID = nil
    }

    /// Double-click on text: retype it in place.
    func editText(_ a: Annotation) {
        commitPendingText()
        select(a)
        editingTextID = a.id
        textInput = a.text
        pendingTextAt = a.start
    }

    // MARK: Pointer (image points)

    /// `slop` is 6pt at the current zoom, in image points.
    func beginDrag(at p: CGPoint, clickCount: Int, slop: CGFloat) {
        commitPendingText()
        current = nil
        dragBefore = snapshot
        if tool == .crop, let crop = cropRect, let h = Handle.box.first(where: { $0.position(on: crop).distance(to: p) <= slop }) {
            drag = .crop(crop, h)
        } else if let a = selected, let h = a.handle(at: p, slop: slop) {
            // The selection's handles work under any tool, so the last arrow can be fixed in place.
            drag = .resize(a, h)
        } else if tool == .select || tool == .text,
                  let hit = drawOrder.last(where: { (tool == .select || $0.tool == .text) && $0.contains(p, slop: slop) }) {
            select(hit)
            if clickCount == 2, hit.tool == .text {
                editText(hit)
                drag = nil
            } else {
                drag = .move(hit, from: p)
            }
        } else {
            select(nil)
            drag = tool == .select ? nil : .draw
        }
    }

    func continueDrag(from start: CGPoint, to p: CGPoint) {
        switch drag {
        case .draw?:
            switch tool {
            case .text, .step:
                break // placed on tap (gesture end)
            case .freehand, .highlight:
                if current == nil {
                    current = Annotation(tool: tool, start: start, end: p, points: [start], color: color, lineWidth: lineWidth)
                }
                current?.points.append(p)
                current?.end = p
            default:
                if current == nil {
                    current = Annotation(tool: tool, start: start, end: p, color: color, lineWidth: lineWidth)
                }
                current?.end = p
            }
        case let .move(original, from)?:
            update(original.id) { $0 = original; $0.move(by: p.x - from.x, p.y - from.y) }
        case let .resize(original, handle)?:
            update(original.id) { $0 = original; $0.drag(handle, to: p) }
        case let .crop(original, handle)?:
            let r = handle.resize(original, to: p).intersection(CGRect(origin: .zero, size: imageSize))
            if r.width > 8, r.height > 8 { cropRect = r }
        case nil:
            break
        }
    }

    func endDrag(from start: CGPoint, at p: CGPoint) {
        defer { drag = nil; dragBefore = nil }
        switch drag {
        case .draw?:
            switch tool {
            case .crop:
                if var cur = current {
                    cur.end = p
                    let rect = cur.rect.intersection(CGRect(origin: .zero, size: imageSize))
                    let crop = (rect.width > 8 && rect.height > 8) ? rect : nil
                    if crop != cropRect {
                        registerUndo("Crop")
                        cropRect = crop
                    }
                }
                current = nil
            case .text:
                pendingTextAt = p
            case .step:
                registerUndo("Step")
                var a = Annotation(tool: .step, start: p, end: p, color: color, lineWidth: lineWidth)
                a.number = stepCounter
                stepCounter += 1
                annotations.append(a)
                select(a)
            default:
                if var cur = current {
                    cur.end = p
                    // A click without a drag would leave a stray arrow or dot; freehand dots are deliberate.
                    if hypot(cur.end.x - cur.start.x, cur.end.y - cur.start.y) > 2 || cur.tool == .freehand || cur.tool == .highlight {
                        registerUndo(cur.tool.name)
                        annotations.append(cur)
                        select(cur)
                    }
                }
                current = nil
            }
        case .move?:
            registerUndo("Move", from: dragBefore)
        case .resize?:
            registerUndo("Resize", from: dragBefore)
        case .crop?:
            registerUndo("Crop", from: dragBefore)
        case nil:
            break
        }
    }

    private func update(_ id: UUID, _ change: (inout Annotation) -> Void) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        change(&annotations[i])
    }

    // MARK: Zoom

    private static let zoomSteps: [CGFloat] = [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8]

    var scale: CGFloat { zoomFactor ?? fittedScale }

    func zoom(_ direction: Int) {
        if direction > 0 {
            zoomFactor = Self.zoomSteps.first(where: { $0 > scale * 1.01 }) ?? Self.zoomSteps.last
        } else {
            zoomFactor = Self.zoomSteps.last(where: { $0 < scale * 0.99 }) ?? Self.zoomSteps.first
        }
    }

    /// "1280 × 742 · 75%", plus " · Cropped to 800 × 600" in the pixels Save will write.
    var subtitle: String {
        let ppp = pxPerPoint
        func px(_ v: CGFloat) -> Int { Int((v * ppp).rounded()) }
        var text = "\(px(imageSize.width)) × \(px(imageSize.height)) · \(Int((scale * 100).rounded()))%"
        if let c = cropRect {
            text += " · Cropped to \(px(c.maxX) - px(c.minX)) × \(px(c.maxY) - px(c.minY))"
        }
        return text
    }

    // MARK: Private info

    /// A private item's box in image points, padded so the bar clears the glyphs: 20% of its
    /// height above and below, half its height either side, clamped to the image.
    static func redactionRect(for box: CGRect, in size: CGSize) -> CGRect {
        let r = CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
        return r.insetBy(dx: -r.height / 2, dy: -r.height * 0.2).intersection(CGRect(origin: .zero, size: size))
    }

    func setPrivateItems(_ items: [PrivateItem]) {
        privateRects = items.map { Self.redactionRect(for: $0.box, in: imageSize) }.filter { !$0.isEmpty }
    }

    /// Private info no bar covers yet; "Redact N" counts these.
    var unresolvedPrivateRects: [CGRect] {
        privateRects.filter { r in
            !annotations.contains { $0.tool == .redact && $0.rect.insetBy(dx: -0.5, dy: -0.5).contains(r) }
        }
    }

    /// Redact N: one undo step, then the found → bar motion unless Reduce Motion is on.
    func redactPrivateInfo() {
        let rects = unresolvedPrivateRects
        guard !rects.isEmpty else { return }
        registerUndo("Redact")
        let bars = rects.map { Annotation(tool: .redact, start: $0.origin, end: CGPoint(x: $0.maxX, y: $0.maxY)) }
        annotations += bars
        previewingPrivate = false
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        landingBars = bars
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.landingBars = [] }
    }

    private static func pixelate(_ image: NSImage) -> NSImage? {
        guard let tiff = image.tiffRepresentation, let ci = CIImage(data: tiff),
              let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(max(12, ci.extent.width / 90), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let out = filter.outputImage?.cropped(to: ci.extent) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let result = NSImage(size: image.size)
        result.addRepresentation(rep)
        return result
    }

    // MARK: - Final rendering (AppKit, bottom-left origin)

    /// Device pixels per image point.
    var pxPerPoint: CGFloat {
        let px = image.representations.map(\.pixelsWide).max() ?? 0
        // Vector reps (PDF captures) report 0 pixels; rasterize those at screen scale, not 1x.
        return px > 0 ? max(1, CGFloat(px) / imageSize.width) : (NSScreen.main?.backingScaleFactor ?? 2)
    }

    func renderFinal() -> NSImage {
        let pxPerPoint = self.pxPerPoint
        // Crop and padding on whole device pixels, so the image is copied rather than resampled.
        func snap(_ v: CGFloat) -> CGFloat { (v * pxPerPoint).rounded() / pxPerPoint }
        let pad = snap(beautifyOn ? padding : 0)
        let c = cropRect ?? CGRect(origin: .zero, size: imageSize)
        let src = CGRect(x: snap(c.minX), y: snap(c.minY), width: snap(c.maxX) - snap(c.minX), height: snap(c.maxY) - snap(c.minY))
        let outPointSize = CGSize(width: src.width + pad * 2, height: src.height + pad * 2)

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((outPointSize.width * pxPerPoint).rounded()),
            pixelsHigh: Int((outPointSize.height * pxPerPoint).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = outPointSize

        NSGraphicsContext.saveGraphicsState()
        let gctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = gctx
        let cg = gctx.cgContext

        let imgRect = NSRect(x: pad, y: pad, width: src.width, height: src.height)
        // Source rect within the original image, bottom-left origin (for cropping).
        let srcBL = NSRect(x: src.minX, y: imageSize.height - src.maxY, width: src.width, height: src.height)

        if beautifyOn {
            let preset = BackgroundPreset.all[backgroundIndex % BackgroundPreset.all.count]
            let gradient = NSGradient(colors: preset.colors)!
            gradient.draw(in: NSRect(origin: .zero, size: outPointSize), angle: -60)

            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: -6), blur: 30, color: NSColor.black.withAlphaComponent(0.45).cgColor)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: imgRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            cg.restoreGState()

            cg.saveGState()
            NSBezierPath(roundedRect: imgRect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
            image.draw(in: imgRect, from: srcBL, operation: .sourceOver, fraction: 1)
            cg.restoreGState()
        } else {
            image.draw(in: imgRect, from: srcBL, operation: .sourceOver, fraction: 1)
        }

        // Annotations: convert from top-left image space into the padded,
        // crop-relative, bottom-left canvas.
        let h = imageSize.height
        func cv(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - src.minX + pad, y: src.maxY - p.y + pad) }
        func cvRect(_ r: CGRect) -> CGRect { CGRect(x: r.minX - src.minX + pad, y: src.maxY - r.maxY + pad, width: r.width, height: r.height) }

        // Keep markup outside the crop or image off the backdrop, as the preview's clipShape does.
        if beautifyOn { NSBezierPath(roundedRect: imgRect, xRadius: cornerRadius, yRadius: cornerRadius).addClip() }

        for a in drawOrder {
            let ns = a.color
            switch a.tool {
            case .rect:
                ns.setStroke()
                let p = NSBezierPath(roundedRect: cvRect(a.rect), xRadius: 2, yRadius: 2)
                p.lineWidth = a.lineWidth
                p.stroke()
            case .ellipse:
                ns.setStroke()
                let p = NSBezierPath(ovalIn: cvRect(a.rect))
                p.lineWidth = a.lineWidth
                p.stroke()
            case .line:
                ns.setStroke()
                let p = NSBezierPath()
                p.move(to: cv(a.start)); p.line(to: cv(a.end))
                p.lineWidth = a.lineWidth
                p.lineCapStyle = .round
                p.stroke()
            case .arrow:
                ns.setStroke(); ns.setFill()
                let s = cv(a.start), e = cv(a.end)
                let angle = atan2(e.y - s.y, e.x - s.x)
                let head = max(12, a.lineWidth * 3.5)
                let lineEnd = CGPoint(x: e.x - cos(angle) * head * 0.7, y: e.y - sin(angle) * head * 0.7)
                let p = NSBezierPath()
                p.move(to: s); p.line(to: lineEnd)
                p.lineWidth = a.lineWidth
                p.lineCapStyle = .round
                p.stroke()
                let tip = NSBezierPath()
                tip.move(to: e)
                tip.line(to: CGPoint(x: e.x - cos(angle - 0.45) * head, y: e.y - sin(angle - 0.45) * head))
                tip.line(to: CGPoint(x: e.x - cos(angle + 0.45) * head, y: e.y - sin(angle + 0.45) * head))
                tip.close()
                tip.fill()
            case .highlight, .freehand:
                let isHighlight = a.tool == .highlight
                (isHighlight ? ns.withAlphaComponent(0.4) : ns).setStroke()
                guard a.points.count > 1 else { break }
                let p = NSBezierPath()
                p.move(to: cv(a.points[0]))
                for pt in a.points.dropFirst() { p.line(to: cv(pt)) }
                p.lineWidth = isHighlight ? a.lineWidth * 5 : a.lineWidth
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                p.stroke()
            case .text:
                let attr = NSAttributedString(string: a.text, attributes: [
                    .font: NSFont.boldSystemFont(ofSize: a.fontSize),
                    .foregroundColor: ns,
                ])
                let size = attr.size()
                let top = cv(a.start)
                attr.draw(at: CGPoint(x: top.x, y: top.y - size.height))
            case .step:
                let r = a.stepRadius
                let center = cv(a.start)
                ns.setFill()
                NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)).fill()
                let attr = NSAttributedString(string: "\(a.number)", attributes: [
                    .font: NSFont.boldSystemFont(ofSize: r * 1.1),
                    .foregroundColor: NSColor.white,
                ])
                let size = attr.size()
                attr.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
            case .redact:
                Brand.nsBar.setFill()
                NSBezierPath(roundedRect: cvRect(a.rect), xRadius: 2, yRadius: 2).fill()
            case .pixelate:
                guard let pix = pixelatedImage else { break }
                let dest = cvRect(a.rect)
                // Source rect in the pixelated image, bottom-left origin.
                let pixSrc = CGRect(x: a.rect.minX, y: h - a.rect.maxY, width: a.rect.width, height: a.rect.height)
                pix.draw(in: dest, from: pixSrc, operation: .sourceOver, fraction: 1)
            case .crop, .select:
                break // crop is a model property and select a pointer, never stored as annotations
            }
        }

        NSGraphicsContext.restoreGraphicsState()

        let final = NSImage(size: outPointSize)
        final.addRepresentation(rep)
        return final
    }

    func save(to destination: URL? = nil) throws {
        commitPendingText()
        var target = destination ?? url
        let type: NSBitmapImageRep.FileType
        switch target.pathExtension.lowercased() {
        case "jpg", "jpeg": type = .jpeg
        case "tif", "tiff": type = .tiff
        case "png": type = .png
        default:
            // NSBitmapImageRep can't write HEIC/PDF/GIF: save a sibling .png (never an existing file)
            // instead of putting PNG bytes under the original's name.
            type = .png
            let base = target.deletingPathExtension()
            target = base.appendingPathExtension("png")
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent) \(n).png")
                n += 1
            }
        }
        let rendered = renderFinal()
        guard let tiff = rendered.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: type, properties: [.compressionFactor: 0.92]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        // Not .atomic: that swaps in a new inode and drops Finder tags and the CaptureTag xattr.
        let tmp = Prefs.replacementTempURL(for: target)
        do {
            try data.write(to: tmp)
            _ = try FileManager.default.replaceItemAt(target, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        url = target
        savedSnapshot = snapshot
        Recents.add(target)
        NotificationCenter.default.post(name: AppServices.capturesChanged, object: target)
    }

    func copyToClipboard() {
        commitPendingText()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([renderFinal()])
    }
}

extension EditorModel {
    /// Writes a solid bar over each item into the file in place. Returns false if nothing was written.
    static func applyRedactions(to url: URL, items: [PrivateItem]) -> Bool {
        // HEIC, PDF and GIF only save as a sibling .png, which would leave this file unredacted.
        guard !items.isEmpty, ["png", "jpg", "jpeg", "tif", "tiff"].contains(url.pathExtension.lowercased()),
              let model = EditorModel(url: url) else { return false }
        model.annotations = items.map { item in
            let r = redactionRect(for: item.box, in: model.imageSize)
            return Annotation(tool: .redact, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY))
        }
        do {
            try model.save()
            return true
        } catch {
            return false
        }
    }
}

// MARK: - View

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @FocusState private var textFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Start of the drag in progress, so a gesture SwiftUI cancelled can't leak into the next one.
    @State private var dragOrigin: CGPoint?
    @State private var pinchStart: CGFloat?
    /// State when a Beautify slider drag began; the whole drag becomes one undo step.
    @State private var sliderStart: EditorModel.Snapshot?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let fit = fitScale(in: geo.size)
                let scale = model.zoomFactor ?? fit
                let size = CGSize(width: model.imageSize.width * scale, height: model.imageSize.height * scale)
                ScrollView([.horizontal, .vertical]) {
                    // Backdrop, padding and shadow scale with zoom, so the preview frames the image as the saved file does.
                    canvas(displaySize: size)
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: model.beautifyOn ? model.cornerRadius * scale : 0))
                        .shadow(color: model.beautifyOn ? .black.opacity(0.45) : .clear, radius: 15 * scale, y: 6 * scale)
                        .padding(model.beautifyOn ? model.padding * scale : 16)
                        .background(model.beautifyOn ? LinearGradient(
                            colors: BackgroundPreset.all[model.backgroundIndex % BackgroundPreset.all.count].swiftUIColors,
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ) : nil)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .simultaneousGesture(pinch)
                .onAppear { model.fittedScale = fit }
                .onChange(of: fit) { model.fittedScale = $0 }
            }
            if model.beautifyOn {
                Divider()
                beautifyBar
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        // The hosting controller owns the window's subtitle; window.subtitle set from AppKit never shows.
        .navigationSubtitle(model.subtitle)
    }

    private func fitScale(in container: CGSize) -> CGFloat {
        // Beautify padding scales with the image, so fit both inside a fixed 16pt margin.
        let pad = model.beautifyOn ? model.padding * 2 : 0
        let availW = max(container.width - 32, 100)
        let availH = max(container.height - 32, 100)
        return min(availW / (model.imageSize.width + pad), availH / (model.imageSize.height + pad), 1)
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { magnification in
                let start = pinchStart ?? model.scale
                pinchStart = start
                model.zoomFactor = min(8, max(min(model.fittedScale, 0.25), start * magnification))
            }
            .onEnded { _ in pinchStart = nil }
    }

    // MARK: Canvas

    private func canvas(displaySize: CGSize) -> some View {
        let scale = displaySize.width / model.imageSize.width
        let landing = Set(model.landingBars.map(\.id))
        let stagger = model.landingBars.count > 1 ? min(0.04, 0.4 / Double(model.landingBars.count - 1)) : 0
        return ZStack(alignment: .topLeading) {
            Image(nsImage: model.image)
                .resizable()
                .interpolation(.high)

            Canvas { ctx, canvasSize in
                for a in model.drawOrder where a.id != model.editingTextID && !landing.contains(a.id) {
                    draw(a, in: &ctx, scale: scale)
                }
                if let cur = model.current { draw(cur, in: &ctx, scale: scale) }
                if let crop = model.cropRect {
                    let r = crop.scaled(scale)
                    var outside = Path(CGRect(origin: .zero, size: canvasSize))
                    outside.addRect(r)
                    ctx.fill(outside, with: .color(.black.opacity(0.4)), style: FillStyle(eoFill: true))
                    ctx.stroke(Path(r), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    if model.tool == .crop { drawHandles(Handle.box.map { $0.position(on: crop) }, in: &ctx, scale: scale) }
                }
                if let selected = model.selected, selected.id != model.editingTextID {
                    drawSelection(selected, in: &ctx, scale: scale)
                }
            }
            .allowsHitTesting(false)

            // Hovering Redact N: what the bars will cover, in found-yellow.
            Canvas { ctx, _ in
                for r in model.unresolvedPrivateRects {
                    ctx.fill(Path(roundedRect: LandingBar.found(r.scaled(scale)), cornerRadius: 2), with: .color(Brand.found.opacity(0.6)))
                }
            }
            .opacity(model.previewingPrivate ? 1 : 0)
            .animation(reduceMotion ? nil : .easeIn(duration: 0.15), value: model.previewingPrivate)
            .allowsHitTesting(false)

            ForEach(Array(model.landingBars.enumerated()), id: \.element.id) { i, bar in
                LandingBar(rect: bar.rect.scaled(scale), delay: Double(i) * stagger)
            }

            if let at = model.pendingTextAt {
                TextField("Text", text: $model.textInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: max(12, model.fontSize * scale * 0.8), weight: .bold))
                    .frame(width: 220)
                    .offset(x: at.x * scale, y: at.y * scale)
                    .focused($textFieldFocused)
                    .onSubmit { model.commitPendingText() }
                    .onAppear { textFieldFocused = true }
            }
        }
        .contentShape(Rectangle())
        .gesture(drawGesture(scale: scale))
    }

    private func drawGesture(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
                let loc = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                if dragOrigin != value.startLocation {
                    dragOrigin = value.startLocation
                    model.beginDrag(at: start, clickCount: clickCount, slop: 6 / scale)
                }
                model.continueDrag(from: start, to: loc)
            }
            .onEnded { value in
                dragOrigin = nil
                let start = CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale)
                let loc = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                model.endDrag(from: start, at: loc)
            }
    }

    /// SwiftUI has no click count; the mouse event being handled carries it. Other event types throw on clickCount.
    private var clickCount: Int {
        guard let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return 1 }
        return event.clickCount
    }

    private func draw(_ a: Annotation, in ctx: inout GraphicsContext, scale: CGFloat) {
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
        let rect = a.rect.scaled(scale)
        let lw = a.lineWidth * scale
        let color = Color(nsColor: a.color)

        switch a.tool {
        case .rect:
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(color), lineWidth: lw)
        case .ellipse:
            ctx.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: lw)
        case .line:
            var p = Path()
            p.move(to: pt(a.start)); p.addLine(to: pt(a.end))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        case .arrow:
            let s = pt(a.start), e = pt(a.end)
            let angle = atan2(e.y - s.y, e.x - s.x)
            let head = max(12, a.lineWidth * 3.5) * scale
            var p = Path()
            p.move(to: s)
            p.addLine(to: CGPoint(x: e.x - cos(angle) * head * 0.7, y: e.y - sin(angle) * head * 0.7))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            var tip = Path()
            tip.move(to: e)
            tip.addLine(to: CGPoint(x: e.x - cos(angle - 0.45) * head, y: e.y - sin(angle - 0.45) * head))
            tip.addLine(to: CGPoint(x: e.x - cos(angle + 0.45) * head, y: e.y - sin(angle + 0.45) * head))
            tip.closeSubpath()
            ctx.fill(tip, with: .color(color))
        case .highlight, .freehand:
            guard a.points.count > 1 else { break }
            var p = Path()
            p.move(to: pt(a.points[0]))
            for point in a.points.dropFirst() { p.addLine(to: pt(point)) }
            let isHighlight = a.tool == .highlight
            ctx.stroke(
                p,
                with: .color(isHighlight ? color.opacity(0.4) : color),
                style: StrokeStyle(lineWidth: isHighlight ? lw * 5 : lw, lineCap: .round, lineJoin: .round)
            )
        case .text:
            ctx.draw(
                Text(a.text)
                    .font(.system(size: a.fontSize * scale, weight: .bold))
                    .foregroundColor(color),
                at: pt(a.start),
                anchor: .topLeading
            )
        case .step:
            let r = a.stepRadius * scale
            let c = pt(a.start)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(color))
            ctx.draw(
                Text("\(a.number)").font(.system(size: r * 1.1, weight: .bold)).foregroundColor(.white),
                at: c, anchor: .center
            )
        case .redact:
            ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Brand.bar))
        case .pixelate:
            guard let pix = model.pixelatedImage else { break }
            var clipped = ctx
            clipped.clip(to: Path(rect))
            clipped.draw(
                Image(nsImage: pix),
                in: CGRect(origin: .zero, size: CGSize(width: model.imageSize.width * scale, height: model.imageSize.height * scale))
            )
        case .crop:
            // Live crop drag preview; the committed crop is drawn by the canvas.
            ctx.stroke(Path(rect), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        case .select:
            break
        }
    }

    private func drawSelection(_ a: Annotation, in ctx: inout GraphicsContext, scale: CGFloat) {
        guard a.handles.isEmpty else {
            drawHandles(a.handles.map(a.position(of:)), in: &ctx, scale: scale)
            return
        }
        // Text, steps and drawings only move, so they get an outline instead of handles.
        ctx.stroke(Path(a.bounds.scaled(scale).insetBy(dx: -3, dy: -3)), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    private func drawHandles(_ points: [CGPoint], in ctx: inout GraphicsContext, scale: CGFloat) {
        for p in points {
            let dot = Path(ellipseIn: CGRect(x: p.x * scale - 4, y: p.y * scale - 4, width: 8, height: 8))
            ctx.fill(dot, with: .color(.white))
            ctx.stroke(dot, with: .color(.accentColor), lineWidth: 1.5)
        }
    }

    // MARK: Beautify

    private var beautifyBar: some View {
        HStack(spacing: 14) {
            Text("Background").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(BackgroundPreset.all) { preset in
                    Button {
                        guard model.backgroundIndex != preset.id else { return }
                        model.registerUndo("Background")
                        model.backgroundIndex = preset.id
                    } label: {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(LinearGradient(colors: preset.swiftUIColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 30, height: 20)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .padding(-3)
                                    .opacity(model.backgroundIndex == preset.id ? 1 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                    .accessibilityLabel("\(preset.name) background")
                    .accessibilityAddTraits(model.backgroundIndex == preset.id ? .isSelected : [])
                }
            }
            Divider().frame(height: 18)
            Text("Padding").font(.caption).foregroundStyle(.secondary)
            Slider(value: $model.padding, in: 16...160, onEditingChanged: { sliderEdit($0, "Padding") })
                .frame(width: 110)
                .accessibilityLabel("Padding")
            Text("Corners").font(.caption).foregroundStyle(.secondary)
            Slider(value: $model.cornerRadius, in: 0...40, onEditingChanged: { sliderEdit($0, "Corners") })
                .frame(width: 90)
                .accessibilityLabel("Corners")
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func sliderEdit(_ editing: Bool, _ name: String) {
        if editing {
            sliderStart = model.snapshot
        } else if let start = sliderStart {
            model.registerUndo(name, from: start)
            sliderStart = nil
        }
    }
}

/// One bar of the brand motion: the found-yellow box turns black and grows 2pt on every side.
private struct LandingBar: View {
    let rect: CGRect
    let delay: Double
    @State private var landed = false

    /// The found highlight sits 2pt inside its bar, so the motion ends exactly on it.
    static func found(_ bar: CGRect) -> CGRect {
        bar.width > 4 && bar.height > 4 ? bar.insetBy(dx: 2, dy: 2) : bar
    }

    var body: some View {
        let r = landed ? rect : Self.found(rect)
        RoundedRectangle(cornerRadius: 2)
            .fill(landed ? Brand.bar : Brand.found.opacity(0.6))
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeInOut(duration: 0.2).delay(delay)) { landed = true } }
    }
}

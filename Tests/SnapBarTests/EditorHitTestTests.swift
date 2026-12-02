import XCTest
import AppKit
@testable import SnapBar

final class EditorHitTestTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EditorHitTestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Hit testing

    func testBoxToolsHitInsideTheirRectGrownBy6() {
        for tool in [AnnoTool.rect, .ellipse, .redact, .pixelate] {
            let a = box(tool, CGRect(x: 100, y: 100, width: 50, height: 40))
            XCTAssertTrue(a.contains(CGPoint(x: 125, y: 120)), "\(tool): inside, hollow or not")
            XCTAssertTrue(a.contains(CGPoint(x: 94, y: 100)), "\(tool): 6pt out")
            XCTAssertFalse(a.contains(CGPoint(x: 93, y: 100)), "\(tool): 7pt out")
            XCTAssertFalse(a.contains(CGPoint(x: 125, y: 147)), "\(tool): 7pt below")
        }
    }

    func testLinesHitWithinTheirWidthOr6() {
        for tool in [AnnoTool.line, .arrow] {
            var a = Annotation(tool: tool, start: .zero, end: CGPoint(x: 100, y: 0))
            a.lineWidth = 4
            XCTAssertTrue(a.contains(CGPoint(x: 50, y: 6)))
            XCTAssertFalse(a.contains(CGPoint(x: 50, y: 6.5)))
            XCTAssertFalse(a.contains(CGPoint(x: 106.5, y: 0)), "measured to the segment, not the whole line")
            a.lineWidth = 8
            XCTAssertTrue(a.contains(CGPoint(x: 50, y: 8)))
            XCTAssertFalse(a.contains(CGPoint(x: 50, y: 8.5)))
        }
    }

    func testDrawingsHitNearAnySegmentAndHighlightsWithin2_5Widths() {
        var d = Annotation(tool: .freehand, start: .zero, end: .zero,
                           points: [.zero, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)], lineWidth: 2)
        XCTAssertTrue(d.contains(CGPoint(x: 105, y: 50)))
        XCTAssertFalse(d.contains(CGPoint(x: 50, y: 50)), "the corner's inside is not on the stroke")
        d.tool = .highlight
        d.lineWidth = 4
        XCTAssertTrue(d.contains(CGPoint(x: 110, y: 50)))
        XCTAssertFalse(d.contains(CGPoint(x: 111, y: 50)))

        let dot = Annotation(tool: .freehand, start: .zero, end: .zero, points: [CGPoint(x: 10, y: 10)])
        XCTAssertTrue(dot.contains(CGPoint(x: 14, y: 10)))
    }

    func testTextHitsInsideItsMeasuredBounds() {
        var t = Annotation(tool: .text, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 10, y: 10))
        t.text = "Hello"
        let size = NSAttributedString(string: "Hello", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)]).size()
        XCTAssertTrue(t.contains(CGPoint(x: 10 + size.width - 1, y: 10 + size.height - 1)))
        XCTAssertFalse(t.contains(CGPoint(x: 10 + size.width + 1, y: 12)))
        XCTAssertFalse(t.contains(CGPoint(x: 9, y: 12)))
    }

    func testStepsHitInsideTheirCircle() {
        let s = Annotation(tool: .step, start: CGPoint(x: 50, y: 50), end: CGPoint(x: 50, y: 50)) // radius 12 + 2 × 4
        XCTAssertTrue(s.contains(CGPoint(x: 70, y: 50)))
        XCTAssertFalse(s.contains(CGPoint(x: 65, y: 65)), "inside the bounding square, outside the circle")
    }

    func testTopmostWinsAndBarsStayOnTop() throws {
        let model = try XCTUnwrap(EditorModel(url: makePNG()))
        let lower = box(.rect, CGRect(x: 0, y: 0, width: 100, height: 100))
        let bar = box(.redact, CGRect(x: 60, y: 60, width: 20, height: 20))
        let upper = box(.ellipse, CGRect(x: 50, y: 50, width: 100, height: 100))
        model.annotations = [lower, bar, upper]
        XCTAssertEqual(model.annotation(at: CGPoint(x: 70, y: 70))?.id, bar.id)
        XCTAssertEqual(model.annotation(at: CGPoint(x: 90, y: 90))?.id, upper.id)
        XCTAssertEqual(model.annotation(at: CGPoint(x: 10, y: 10))?.id, lower.id)
        XCTAssertNil(model.annotation(at: CGPoint(x: 190, y: 5)))

        model.annotations.append(box(.pixelate, CGRect(x: 0, y: 0, width: 200, height: 100)))
        XCTAssertEqual(model.drawOrder.last?.id, bar.id, "pixelation drawn later must not paint over a bar")
        XCTAssertEqual(model.annotation(at: CGPoint(x: 70, y: 70))?.id, bar.id)
    }

    // MARK: Handles

    func testHandlesByTool() {
        let r = box(.rect, CGRect(x: 10, y: 20, width: 100, height: 50))
        XCTAssertEqual(r.handles.count, 8)
        XCTAssertEqual(r.handle(at: CGPoint(x: 112, y: 71)), .bottomRight)
        XCTAssertEqual(r.handle(at: CGPoint(x: 60, y: 20)), .top)
        XCTAssertNil(r.handle(at: CGPoint(x: 60, y: 45)))

        let arrow = Annotation(tool: .arrow, start: .zero, end: CGPoint(x: 100, y: 50))
        XCTAssertEqual(arrow.handles, [.start, .end])
        XCTAssertEqual(arrow.handle(at: CGPoint(x: 98, y: 52)), .end)

        for tool in [AnnoTool.text, .step, .freehand, .highlight] {
            XCTAssertTrue(Annotation(tool: tool, start: .zero, end: .zero).handles.isEmpty, "\(tool) only moves")
        }
    }

    func testDraggingAHandlePastTheOppositeEdgeFlipsTheBox() {
        var a = box(.rect, CGRect(x: 10, y: 10, width: 100, height: 50))
        a.drag(.left, to: CGPoint(x: 150, y: 999))
        XCTAssertEqual(a.rect, CGRect(x: 110, y: 10, width: 40, height: 50))

        var line = Annotation(tool: .line, start: .zero, end: CGPoint(x: 10, y: 10))
        line.drag(.end, to: CGPoint(x: 30, y: 5))
        XCTAssertEqual(line.start, .zero)
        XCTAssertEqual(line.end, CGPoint(x: 30, y: 5))
    }

    // MARK: Editing and undo

    func testHandlesWorkUnderAnyToolAndUndoRedoes() throws {
        let model = try XCTUnwrap(EditorModel(url: makePNG()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        model.tool = .arrow

        drag(model, undo, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 60, y: 40))
        XCTAssertEqual(model.annotations.count, 1)
        XCTAssertEqual(model.selected?.tool, .arrow, "the newest drawing is selected")

        drag(model, undo, from: CGPoint(x: 60, y: 40), to: CGPoint(x: 80, y: 40))
        XCTAssertEqual(model.annotations.count, 1, "dragging the end handle draws no second arrow")
        XCTAssertEqual(model.annotations.first?.end, CGPoint(x: 80, y: 40))
        XCTAssertEqual(undo.undoActionName, "Resize")

        undo.undo()
        XCTAssertEqual(model.annotations.first?.end, CGPoint(x: 60, y: 40))
        undo.undo()
        XCTAssertTrue(model.annotations.isEmpty)
        XCTAssertFalse(model.isDirty, "undone back to what the file holds")
        undo.redo()
        undo.redo()
        XCTAssertEqual(model.annotations.first?.end, CGPoint(x: 80, y: 40))
        XCTAssertTrue(model.isDirty)
    }

    func testRedactIsOneUndoStepAndCountsOnlyUncoveredItems() throws {
        let model = try XCTUnwrap(EditorModel(url: makePNG()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        model.setPrivateItems([
            PrivateItem(kind: .email, box: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.1)),
            PrivateItem(kind: .key, box: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.1)),
        ])
        XCTAssertEqual(model.unresolvedPrivateRects.count, 2)

        undo.beginUndoGrouping()
        model.redactPrivateInfo()
        undo.endUndoGrouping()
        XCTAssertEqual(model.annotations.filter { $0.tool == .redact }.count, 2)
        XCTAssertTrue(model.unresolvedPrivateRects.isEmpty)

        undo.undo()
        XCTAssertTrue(model.annotations.isEmpty, "both bars go in one step")
        XCTAssertEqual(model.unresolvedPrivateRects.count, 2)
        undo.redo()
        XCTAssertEqual(model.annotations.count, 2)
    }

    // MARK: Redaction

    func testRedactionRectIsPaddedAndClamped() {
        let size = CGSize(width: 1000, height: 500)
        // 100,100 200×20: 20% of the height (4) above and below, half of it (10) either side.
        assertEqual(EditorModel.redactionRect(for: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.04), in: size),
                    CGRect(x: 90, y: 96, width: 220, height: 28))
        assertEqual(EditorModel.redactionRect(for: CGRect(x: 0, y: 0, width: 0.1, height: 0.04), in: size),
                    CGRect(x: 0, y: 0, width: 110, height: 24))
    }

    func testApplyRedactionsWritesBarsIntoTheFileInPlace() throws {
        let url = try makePNG()
        CaptureTag.mark(url)
        defer { Recents.remove(url) }
        let item = PrivateItem(kind: .email, box: CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.2))

        XCTAssertTrue(EditorModel.applyRedactions(to: url, items: [item]))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        XCTAssertEqual(rep.pixelsWide, 200)
        XCTAssertLessThan(try brightness(rep, x: 100, y: 20), 0.1, "the bar covers the item")
        XCTAssertGreaterThan(try brightness(rep, x: 100, y: 80), 0.9, "boxes are top-left based, the rest is untouched")
        XCTAssertTrue(CaptureTag.isMarked(url), "written in place, so the capture tag survives")

        XCTAssertFalse(EditorModel.applyRedactions(to: url, items: []))
        XCTAssertFalse(EditorModel.applyRedactions(to: folder.appendingPathComponent("capture.heic"), items: [item]),
                       "HEIC can only become a sibling .png, which would leave the original unredacted")
    }

    // MARK: Helpers

    private func box(_ tool: AnnoTool, _ r: CGRect) -> Annotation {
        Annotation(tool: tool, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY))
    }

    private func drag(_ model: EditorModel, _ undo: UndoManager, from a: CGPoint, to b: CGPoint) {
        undo.beginUndoGrouping()
        model.beginDrag(at: a, clickCount: 1, slop: 6)
        model.continueDrag(from: a, to: b)
        model.endDrag(from: a, at: b)
        undo.endUndoGrouping()
    }

    /// A white 200×100 PNG.
    private func makePNG() throws -> URL {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 100).fill()
        NSGraphicsContext.restoreGraphicsState()
        let url = folder.appendingPathComponent("capture.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    private func brightness(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> CGFloat {
        try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
    }

    private func assertEqual(_ a: CGRect, _ b: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 1e-9, "\(a) vs \(b)", file: file, line: line)
        }
    }
}

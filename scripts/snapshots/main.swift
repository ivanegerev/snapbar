// Dev tool: renders every SnapBar surface to PNGs (light or dark) for design review.
// `detect <png> [--redact]` instead prints the private-info boxes SnapBar finds in a capture, for the site hero;
// with --redact it also burns the bars into the file with SnapBar's own Redact and prints the bars instead.
// Compiled together with the app sources (minus main.swift) by scripts/snapshots.sh, which
// runs it under a throwaway CFFIXED_USER_HOME so the real index and settings stay untouched.
import AppKit
import AVFoundation
import SwiftUI

let args = CommandLine.arguments
let fm = FileManager.default
Prefs.register()

func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

/// Hands `url` to SnapBar's own capture index, the way a finished capture does, and waits until it is read.
func indexNow(_ url: URL, app: String? = nil, isNew: Bool = false) {
    _ = CaptureIndex.shared // it only hears capturesChanged once it exists
    var done = false
    let token = NotificationCenter.default.addObserver(forName: CaptureIndex.didUpdate, object: nil, queue: nil) { note in
        if (note.object as? URL)?.path == url.path { done = true }
    }
    var info: [String: Any] = ["isNewCapture": isNew]
    if let app { info["sourceApp"] = app }
    NotificationCenter.default.post(name: AppServices.capturesChanged, object: url, userInfo: info)
    let deadline = Date().addingTimeInterval(60)
    while !done && Date() < deadline { pump(0.1) }
    NotificationCenter.default.removeObserver(token)
    if !done { print("index timed out for", url.lastPathComponent) }
}

// MARK: - detect <png>

if (args.count == 3 || args.count == 4) && args[1] == "detect" {
    let burn = args.count == 4 && args[3] == "--redact"
    struct Box: Encodable { let kind: String; let x, y, w, h: Double }
    struct Detected: Encodable { let image: String; let width, height: Int; let items: [Box] }

    let url = URL(fileURLWithPath: args[2]).standardizedFileURL
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int
    else {
        fputs("can't read \(url.path)\n", stderr)
        exit(1)
    }
    indexNow(url, isNew: true)
    // Percent of the image, top-left origin, two decimals: ready for absolutely positioned spans.
    func pct(_ v: CGFloat) -> Double { (Double(v) * 10000).rounded() / 100 }
    let found = CaptureIndex.shared.entry(for: url)?.privateItems ?? []
    let size = CGSize(width: width, height: height)
    let items = found.map { item -> Box in
        // The bar Redact draws is the text box padded; same proportions in pixels or points.
        let r = burn ? EditorModel.redactionRect(for: item.box, in: size) : item.box
        let b = burn ? CGRect(x: r.minX / size.width, y: r.minY / size.height, width: r.width / size.width, height: r.height / size.height) : r
        return Box(kind: item.kind.rawValue, x: pct(b.minX), y: pct(b.minY), w: pct(b.width), h: pct(b.height))
    }
    if burn && !EditorModel.applyRedactions(to: url, items: found) {
        fputs("couldn't redact \(url.path)\n", stderr)
        exit(1)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let json = try encoder.encode(Detected(image: url.lastPathComponent, width: width, height: height, items: items))
    print(String(decoding: json, as: UTF8.self))
    exit(0)
}

// MARK: - Snapshots

guard args.count >= 2 else {
    fputs("usage: snapshots <out-dir> [light|dark] | snapshots detect <png> [--redact]\n", stderr)
    exit(1)
}
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let dark = args.dropFirst(2).first == "dark"
try? fm.createDirectory(at: out, withIntermediateDirectories: true)

// Sample captures live in a scratch folder so Captures never shows the user's real files.
let samples = out.appendingPathComponent("SnapBar", isDirectory: true)
try? fm.removeItem(at: samples)
try? fm.createDirectory(at: samples, withIntermediateDirectories: true)
UserDefaults.standard.set(samples.path, forKey: "saveDir")
UserDefaults.standard.set(true, forKey: "hasOnboarded")

/// Starts the 7-day trial `daysAgo` days ago (2 gives "5 days left", 10 an ended trial).
func setTrialStart(daysAgo: Double) {
    UserDefaults.standard.set(Date().addingTimeInterval(-daysAgo * 86400), forKey: "firstLaunchDate")
}
setTrialStart(daysAgo: 2)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// This binary has no bundle, so without this windows that show the app icon get a generic folder.
app.applicationIconImage = NSImage(contentsOfFile: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/SnapBar.icns").standardizedFileURL.path)
app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
// Active, so title bars look the way a real capture shows them.
app.activate(ignoringOtherApps: true)

// A plain wallpaper under every window: materials blur it, never whatever the user has on screen.
let wallpaper = dark ? NSColor(deviceWhite: 0.17, alpha: 1) : NSColor(deviceWhite: 0.86, alpha: 1)
let backdrop = NSWindow(contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
                        styleMask: .borderless, backing: .buffered, defer: false)
backdrop.backgroundColor = wallpaper
backdrop.isReleasedWhenClosed = false
backdrop.orderFrontRegardless()

func png(_ view: NSView) -> Data? {
    view.layoutSubtreeIfNeeded()
    guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
}

func save(_ view: NSView, _ name: String) {
    guard let data = png(view) else { print("skip", name); return }
    try? data.write(to: out.appendingPathComponent(name + ".png"))
    print("wrote", name)
}

/// The window server's own image of one window, as Capture Window takes it: title bar, materials
/// and layer-backed content included. Needs Screen Recording for whoever runs the script.
@discardableResult
func shoot(windowNumber: Int, _ name: String, shadow: Bool = true) -> Bool {
    let path = out.appendingPathComponent(name + ".png").path
    try? fm.removeItem(atPath: path)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-l\(windowNumber)"] + (shadow ? [] : ["-o"]) + [path]
    guard (try? proc.run()) != nil else { return false }
    proc.waitUntilExit()
    return proc.terminationStatus == 0 && fm.fileExists(atPath: path)
}

/// Runs `open`, then captures every window it put on screen and closes it again.
/// Without Screen Recording it falls back to an offscreen render, which drops materials and layers.
func capture(_ name: String, settle: Double = 1.2, shadow: Bool = true, _ open: () -> Void, then: ((NSWindow) -> Void)? = nil) {
    let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
    open()
    pump(settle)
    let new = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
    for (i, w) in new.enumerated() {
        then?(w)
        // Key and active, or the window server draws grey traffic lights and disabled-looking toolbar items.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        pump(0.3)
        let file = new.count > 1 ? "\(name)-\(i)" : name
        if shoot(windowNumber: w.windowNumber, file, shadow: shadow) {
            print("wrote", file)
        } else if let v = w.contentView?.superview ?? w.contentView {
            save(v, file)
        }
        w.close()
    }
    pump(0.2)
}

/// The thumbnail as the site shows it: in the corner of a plain screen, 680 × 400 points.
func corner(_ name: String) {
    guard let panel = NSImage(contentsOf: out.appendingPathComponent(name + ".png")),
          let rep = panel.representations.first else { return }
    let canvas = NSSize(width: 1360, height: 800)
    let img = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    // The capture includes the shadow; the panel itself is 264 pt wide (ThumbnailModel.width), 16 pt from the corner.
    let panelWidth: CGFloat = 264 * 2
    let shadowMargin = (img.width - panelWidth) / 2
    let origin = NSPoint(x: canvas.width - 32 - panelWidth - shadowMargin, y: 32 - shadowMargin * 1.3)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width), pixelsHigh: Int(canvas.height),
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    wallpaper.setFill()
    NSRect(origin: .zero, size: canvas).fill()
    rep.draw(in: NSRect(origin: origin, size: img), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    try? bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + "-corner.png"))
    print("wrote", name + "-corner")
}

/// Opens the real status menu and captures its window while it tracks.
func captureMenu(_ name: String) {
    let controller = StatusItemController(services: services)
    guard let item = Mirror(reflecting: controller).children.first(where: { $0.label == "statusItem" })?.value as? NSStatusItem,
          let button = item.button else { print("skip", name); return }
    // Status menus follow the menu bar's appearance, not the app's.
    item.menu?.appearance = app.appearance
    pump(0.5)
    var tries = 0
    // The menu window shows up a moment after tracking starts; poll for it, then end tracking.
    let timer = Timer(timeInterval: 0.3, repeats: true) { timer in
        tries += 1
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let id = infos.first(where: { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == menuLevel })?[kCGWindowNumber as String] as? Int
        // One extra tick so the menu has drawn.
        guard (id != nil && tries > 1) || tries >= 15 else { return }
        if let id, shoot(windowNumber: id, name) { print("wrote", name) } else { print("skip", name) }
        timer.invalidate()
        item.menu?.cancelTracking()
    }
    RunLoop.main.add(timer, forMode: .common)
    button.performClick(nil)
    pump(0.3)
    NSStatusBar.system.removeStatusItem(item)
    withExtendedLifetime(controller) {}
}

/// Depth-first search of the accessibility tree for a control whose label contains `text`.
func pressControl(labelled text: String, in element: Any) -> Bool {
    guard let e = element as? NSObject & NSAccessibilityProtocol else { return false }
    func has(_ name: String) -> Bool { e.responds(to: Selector(name)) }
    let label: String? = has("accessibilityLabel") ? e.accessibilityLabel() : nil
    let title: String? = has("accessibilityTitle") ? e.accessibilityTitle() : nil
    if ((label ?? "") + (title ?? "")).contains(text), has("accessibilityPerformPress"), e.accessibilityPerformPress() { return true }
    let children: [Any]? = has("accessibilityChildren") ? e.accessibilityChildren() : nil
    return (children ?? []).contains { pressControl(labelled: text, in: $0) }
}

// MARK: Sample captures

/// A plain document "screenshot" with large text, so Vision reads it reliably.
func makeSample(_ date: Date, title: String, lines: [String]) -> URL {
    let size = NSSize(width: 1440, height: 900)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let text = NSColor(deviceWhite: 0.12, alpha: 1)
    NSColor(deviceWhite: 1, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    NSColor(deviceWhite: 0.95, alpha: 1).setFill()
    NSRect(x: 0, y: size.height - 72, width: size.width, height: 72).fill()
    NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: text])
        .draw(at: NSPoint(x: 48, y: size.height - 54))
    var y = size.height - 150
    for line in lines {
        NSAttributedString(string: line, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 30, weight: .regular), .foregroundColor: text])
            .draw(at: NSPoint(x: 48, y: y))
        y -= 64
    }
    NSGraphicsContext.restoreGraphicsState()

    let url = samples.appendingPathComponent("Screenshot \(stamp(date)).png")
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    try? fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
    return url
}

func stamp(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return f.string(from: date)
}

func makeMovie(from image: NSImage, to url: URL) {
    try? fm.removeItem(at: url)
    let (w, h) = (960, 600)
    let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    for i in 0..<30 {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
        ctx.draw(cg, in: CGRect(x: -i * 3, y: 0, width: w + 120, height: h))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 15))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
}

let cal = Calendar.current
func today(_ h: Int, _ m: Int, daysAgo: Int = 0) -> Date {
    let day = cal.date(byAdding: .day, value: -daysAgo, to: Date())!
    return cal.date(bySettingHour: h, minute: m, second: 0, of: day)!
}

// Obviously fake values: an example.com address, a made-up test key and Stripe's public test card.
let privateShot = makeSample(today(9, 3), title: "Deploy notes", lines: [
    "# staging",
    // A space before each value: Vision boxes whole tokens, so "KEY=value" would bar the name too.
    "Owner: jane@example.com",
    "Stripe key: sk_" + "test_EXAMPLEfakeKEYforSnapBar", // split so push protection doesn't flag the fake key
    "Test card: 4242 4242 4242 4242",
    "Region: eu-west-1",
])
let invoiceShot = makeSample(today(8, 41), title: "Invoice 2041", lines: [
    "Northwind Studio",
    "Invoice 2041 for November",
    "Due 15 December 2026",
    "Total 1,240.00 USD",
])
let chatShot = makeSample(today(16, 20, daysAgo: 1), title: "#design", lines: [
    "Mara: the new menu ships Friday",
    "Leo: send the invoice to finance first",
    "Mara: done, thanks",
])
let checklistShot = makeSample(today(11, 5, daysAgo: 4), title: "Release checklist", lines: [
    "Bump the version to 2.0",
    "Write the release notes",
    "Tag v2.0 and upload the zip",
])
let movie = samples.appendingPathComponent("Screen Recording \(stamp(today(9, 10))).mov")
makeMovie(from: NSImage(contentsOf: checklistShot)!, to: movie)
try? fm.setAttributes([.creationDate: today(9, 10), .modificationDate: today(9, 10)], ofItemAtPath: movie.path)

// The private sample is indexed later, while its thumbnail is up, like a fresh capture.
for (url, app) in [(invoiceShot, "Mail"), (chatShot, "Slack"), (checklistShot, "Safari"), (movie, "Keynote")] {
    indexNow(url, app: app)
}

let services = AppServices.shared

// MARK: Renders

/// The site hero, light only: a sample text window (not Terminal) with fake private data, captured without its shadow
/// so the detector's boxes are percentages of the window itself.
if !dark {
    capture("hero", settle: 1, shadow: false, {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 568),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "deploy — zsh — 112×30"
        w.isReleasedWhenClosed = false
        let text = NSTextView(frame: w.contentLayoutRect)
        text.textContainerInset = NSSize(width: 14, height: 14)
        let spaced = NSMutableParagraphStyle()
        spaced.lineSpacing = 16 // room for Redact's padding, so the bars stay separate
        text.defaultParagraphStyle = spaced
        text.font = .monospacedSystemFont(ofSize: 20, weight: .regular)
        text.textColor = .textColor
        text.backgroundColor = .textBackgroundColor
        // Split so secret scanners don't take the fake key in this file for a real one.
        let key = "sk_" + "test_" + "51Hq8ZvT3nRk2WbX9cLm4PdYe7Ug"
        text.string = """
        Last login: Wed Dec  2 09:14:07 on ttys002
        jamie@studio deploy % cat billing.env
        # Billing service, production
        owner: jamie@example.com
        stripe_key: \(key)
        test_card: 4242 4242 4242 4242
        region: us-east-1
        jamie@studio deploy % ./deploy.sh --env production
        Building billing-service 2.4.1 ... done
        Uploading to us-east-1 ... done
        jamie@studio deploy %
        """
        w.contentView = text
        w.center()
        w.makeKeyAndOrderFront(nil)
    })
}

captureMenu("menu")

// The first thumbnail carries the one-time coach caption; the second is the everyday look.
// CFFIXED_USER_HOME doesn't redirect cfprefsd, so the flag survives from earlier runs.
UserDefaults.standard.removeObject(forKey: "thumbnailCoachShown")
capture("thumbnail-first") { ThumbnailPanel.show(for: invoiceShot, services: services) }
capture("thumbnail") { ThumbnailPanel.show(for: checklistShot, services: services) }
capture("thumbnail-movie") { ThumbnailPanel.show(for: movie, services: services) }
capture("thumbnail-private", settle: 1.5) {
    ThumbnailPanel.show(for: privateShot, services: services)
    indexNow(privateShot, app: "Terminal", isNew: true)
}
corner("thumbnail")
corner("thumbnail-private")

// Arrows, steps and one bar, as on the site.
capture("editor", settle: 2, { EditorWindowController.open(privateShot) }, then: { w in
    guard let delegate = w.delegate, let model = Mirror(reflecting: delegate).descendant("model") as? EditorModel
    else { print("no editor model"); return }
    model.annotations += [
        Annotation(tool: .arrow, start: CGPoint(x: 1100, y: 580), end: CGPoint(x: 650, y: 345), lineWidth: 6),
        Annotation(tool: .step, start: CGPoint(x: 545, y: 200), end: CGPoint(x: 545, y: 200), number: 1),
        Annotation(tool: .step, start: CGPoint(x: 910, y: 262), end: CGPoint(x: 910, y: 262), number: 2),
    ]
    if let r = model.privateRects.first {
        model.annotations.append(Annotation(tool: .redact, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY)))
    }
    pump(0.6)
})
capture("clip-editor", settle: 2.5, { ClipEditorWindowController.open(movie) }, then: { w in
    (w.windowController as? ClipEditorWindowController)?.trim(nil)
    pump(1.2)
})

capture("captures", settle: 2.5) { HistoryWindowController.shared.show() }
func searchCaptures(_ query: String) {
    HistoryWindowController.shared.show(focusSearch: true)
    pump(0.8)
    let field = NSApp.windows.lazy.compactMap { $0.toolbar?.items.lazy.compactMap { $0 as? NSSearchToolbarItem }.first }.first?.searchField
    guard let field else { print("no search field in Captures"); return }
    field.stringValue = query
    field.sendAction(field.action, to: field.target)
}
capture("captures-search", settle: 2.5) { searchCaptures("invoice") }

for tab in SettingsTab.allCases {
    capture("settings-\(tab)", settle: 1) { SettingsWindowController.shared.show(tab: tab) }
}

// Steps follow the live Screen Recording grant of this process, so only the current step can be shown.
Prefs.hasOnboarded = false
Prefs.onboardingStep = 0
capture("onboarding") { PermissionWindowController.shared.show() }
// An updating 1.x user: already onboarded, so step 1 explains the new signature.
Prefs.hasOnboarded = true
capture("onboarding-update") { PermissionWindowController.shared.show() }

capture("pro") { UpgradeWindowController.shared.show() }
capture("pro-key", { UpgradeWindowController.shared.show() }, then: { w in
    // SwiftUI builds its accessibility tree only for a client, so fall back to clicking the chevron.
    if !pressControl(labelled: "License Key", in: w) {
        let point = NSPoint(x: 23, y: 31)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                w.sendEvent(e)
            }
        }
    }
    pump(0.8)
})
capture("pro-pin") { UpgradeWindowController.shared.show(feature: .pin) }
setTrialStart(daysAgo: 10)
capture("pro-ended") { UpgradeWindowController.shared.show() }
// Free search: file names only, with the row offering text matches.
capture("captures-search-free", settle: 2.5) { searchCaptures("invoice") }
setTrialStart(daysAgo: 2)

capture("pin") { PinWindow.show(invoiceShot) }

capture("toast", settle: 0.5) { Toast.show("Copied 214 characters", symbol: "text.viewfinder") }
capture("toast-action", settle: 0.5) {
    Toast.show("Moved to Trash", symbol: "trash", action: Toast.Action(title: "Undo", handler: {}))
}
capture("toast-trial", settle: 0.5) {
    Toast.show("Your Pro trial ends in 2 days.", symbol: "checkmark.seal", action: Toast.Action(title: "Buy…", handler: {}))
}
capture("toast-warning", settle: 0.5) {
    Toast.show("No text found", symbol: "exclamationmark.triangle.fill", style: .warning)
}
exit(0)

// Dev tool: renders every SnapBar surface to PNGs (light or dark) for design review.
// Compiled together with the app sources (minus main.swift) by scripts/snapshots.sh.
import AppKit
import AVFoundation
import SwiftUI

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let dark = CommandLine.arguments.dropFirst(2).first == "dark"
let fm = FileManager.default
try? fm.createDirectory(at: out, withIntermediateDirectories: true)

// Sample captures live in a scratch folder so History never shows the user's real files.
let samples = out.appendingPathComponent("_samples", isDirectory: true)
try? fm.createDirectory(at: samples, withIntermediateDirectories: true)
UserDefaults.standard.set(samples.path, forKey: "saveDir")
UserDefaults.standard.set(true, forKey: "hasOnboarded")

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
Prefs.register()

func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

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

/// Runs `open`, then renders every window it put on screen and hides it again.
func capture(_ name: String, settle: Double = 1.2, _ open: () -> Void) {
    let before = Set(NSApp.windows.map(ObjectIdentifier.init))
    open()
    pump(settle)
    let new = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
    for (i, w) in new.enumerated() {
        if let v = w.contentView { save(v, new.count > 1 ? "\(name)-\(i)" : name) }
        w.orderOut(nil)
    }
}

/// Hosts a SwiftUI view in an off-screen window so AppKit-backed controls render.
func host<V: View>(_ view: V, _ name: String) {
    let hosting = NSHostingView(rootView: view)
    hosting.frame.size = hosting.fittingSize
    let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: hosting.frame.width, height: hosting.frame.height),
                     styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = hosting
    w.orderFrontRegardless()
    pump(0.8)
    save(hosting, name)
    w.orderOut(nil)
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

let services = AppServices.shared

// Settings first: its render doubles as a realistic "screenshot" for the editors.
capture("settings") { SettingsWindowController.shared.show() }
let shot = samples.appendingPathComponent("Screenshot 2026-12-01 at 10.15.30.png")
try? fm.copyItem(at: out.appendingPathComponent("settings.png"), to: shot)
let movie = samples.appendingPathComponent("Screen Recording 2026-12-01 at 10.20.00.mov")
makeMovie(from: NSImage(contentsOf: shot)!, to: movie)
for n in 1...3 {
    let extra = samples.appendingPathComponent("Screenshot 2026-11-3\(n) at 09.0\(n).00.png")
    try? fm.copyItem(at: shot, to: extra)
    Recents.add(extra)
}
Recents.add(movie)
Recents.add(shot)
NotificationCenter.default.post(name: AppServices.capturesChanged, object: nil)
pump(0.5)

host(MenuPopoverView().environmentObject(services), "popover")
capture("upgrade") { UpgradeWindowController.shared.show() }
capture("welcome") { WelcomeWindowController.shared.show() }
capture("permission") { PermissionWindowController.shared.show() }
capture("about") { AboutWindowController.shared.show() }
capture("history", settle: 2.5) { HistoryWindowController.shared.show() }
capture("editor", settle: 2) { EditorWindowController.open(shot) }
capture("clip-editor", settle: 2.5) { ClipEditorWindowController.open(movie) }
capture("thumbnail") { ThumbnailPanel.show(for: shot, services: services) }
capture("pin") { PinWindow.show(shot) }
capture("toast", settle: 0.5) { Toast.show("Copied 214 characters", symbol: "text.viewfinder") }
capture("toast-warning", settle: 0.5) { Toast.show("Can't save to ~/Desktop — pick another folder in Settings", symbol: "exclamationmark.triangle", tint: .orange) }
exit(0)

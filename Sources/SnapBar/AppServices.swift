import AppKit
import AVFoundation
import Combine
import ImageIO

/// Central hub the UI talks to: owns the capture engine, publishes state for
/// SwiftUI, and hosts the actions shared by the menu, hotkeys and thumbnails.
final class AppServices: ObservableObject {
    static let shared = AppServices()

    /// Posted whenever files in the capture folder change (new capture, trash, cleanup).
    /// object URL?, userInfo ["sourceApp": String?, "isNewCapture": Bool].
    static let capturesChanged = Notification.Name("SnapBarCapturesChanged")
    /// Posted once a capture is on the clipboard. object URL, userInfo ["redactedCount": Int].
    static let captureCopied = Notification.Name("SnapBarCaptureCopied")

    static let releasesURL = URL(string: "https://github.com/ivanegerev/snapbar/releases/latest")!

    let capture = CaptureManager()

    @Published private(set) var isRecording = false
    @Published private(set) var recents: [URL] = [] {
        // Keeps the cache to what the Recent menu can show; it otherwise grew for the life of the process.
        didSet { thumbCache = thumbCache.filter { recents.contains($0.key) } }
    }
    @Published private(set) var desktopIconsHidden = false
    /// The newer version the daily check found, e.g. "2.0.1".
    @Published private(set) var availableUpdate: String?

    private var thumbCache: [URL: NSImage] = [:]
    /// New screenshots whose copy waits for the private-info check (auto-redact).
    private var pendingCopies: Set<URL> = []
    /// Opened once redacted, so the editor can't save the original back over the bars.
    private var editAfterCheck: Set<URL> = []

    private init() {
        recents = Recents.list()
        desktopIconsHidden = Self.readDesktopIconsHidden()

        capture.onRecordingStateChange = { [weak self] in
            guard let self else { return }
            self.isRecording = self.capture.isRecording
        }
        // Editors, exports and housekeeping announce file changes here; the URL
        // (when given) may have been overwritten in place, so its thumbnail is stale.
        NotificationCenter.default.addObserver(forName: Self.capturesChanged, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let url = note.object as? URL {
                self.thumbCache = self.thumbCache.filter { $0.key.path != url.path }
            } else {
                self.thumbCache.removeAll()
            }
            self.recents = Recents.list()
        }
        NotificationCenter.default.addObserver(forName: CaptureIndex.didUpdate, object: nil, queue: .main) { [weak self] note in
            guard let url = note.object as? URL else { return }
            self?.finishPendingCopy(url)
        }
        capture.onCapture = { [weak self] url in
            guard let self else { return }
            let waits = !Self.isMovie(url) && Self.copyWaitsForCheck
            if waits { self.pendingCopies.insert(url) }
            switch Prefs.afterCapture {
            case .thumbnail: ThumbnailPanel.show(for: url, services: self)
            case .editor where waits: self.editAfterCheck.insert(url)
            case .editor: self.edit(url)
            case .saveOnly: break
            }
            UpgradeWindowController.remindIfTrialEnding()
        }
    }

    // MARK: - Capture actions

    func captureArea() { capture.captureStill(.area) }
    func captureWindow() { capture.captureStill(.window) }
    func captureScreen() { capture.captureStill(.screen) }
    func captureScreen(after seconds: Int) { capture.captureStill(.screen, delaySeconds: seconds) }
    func recordArea() { capture.startRecording(.area) }
    func recordScreen() { capture.startRecording(.screen) }
    func stopRecording() { capture.stopRecording() }

    // MARK: - Tools

    /// Free. Reads QR codes too.
    func copyTextFromScreen() { OCRManager.captureAndCopyText() }

    /// Paste an image from the clipboard into the markup editor.
    func annotateClipboardImage() {
        guard let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else {
            Toast.show("No image on the clipboard", symbol: "clipboard", style: .warning)
            return
        }
        let url = Prefs.newFileURL(prefix: "Pasted", ext: "png")
        do {
            try png.write(to: url)
        } catch {
            CaptureManager.alertCantSave()
            return
        }
        CaptureTag.mark(url)
        Recents.add(url)
        NotificationCenter.default.post(name: Self.capturesChanged, object: url)
        EditorWindowController.open(url)
    }

    func pin(_ url: URL) {
        guard requirePro(.pin) else { return }
        Usage.bump(.pin)
        PinWindow.show(url)
    }

    func pinLastCapture() {
        guard let url = recents.first(where: { !Self.isMovie($0) }) else {
            Toast.show("Nothing to pin yet", symbol: "pin.slash", style: .warning)
            return
        }
        pin(url)
    }

    func annotate(_ url: URL) { EditorWindowController.open(url) }
    func editClip(_ url: URL) { ClipEditorWindowController.open(url) }

    /// Screenshots open in the markup editor, recordings in the clip editor.
    func edit(_ url: URL) {
        if Self.isMovie(url) { editClip(url) } else { annotate(url) }
    }

    // MARK: - Color picker

    private var colorSampler: NSColorSampler?

    /// System eyedropper — pick any pixel on screen, hex lands on the clipboard.
    func pickColor() {
        let sampler = NSColorSampler()
        colorSampler = sampler
        sampler.show { [weak self] color in
            DispatchQueue.main.async {
                self?.colorSampler = nil
                guard let color, let rgb = color.usingColorSpace(.sRGB) else { return }
                let hex = String(
                    format: "#%02X%02X%02X",
                    Int((rgb.redComponent * 255).rounded()),
                    Int((rgb.greenComponent * 255).rounded()),
                    Int((rgb.blueComponent * 255).rounded())
                )
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(hex, forType: .string)
                Toast.show("\(hex) copied", symbol: "eyedropper")
            }
        }
    }

    /// Newest capture; recordings open in the clip editor.
    func editLastCapture() {
        guard let url = recents.first else {
            Toast.show("Nothing to edit yet", symbol: "pencil.slash", style: .warning)
            return
        }
        edit(url)
    }

    func copyImage(_ url: URL, toast: Bool = true) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let image = NSImage(contentsOf: url) {
            pb.writeObjects([image])
        } else {
            pb.writeObjects([url as NSURL])
        }
        if toast { Toast.show("Copied") }
    }

    // MARK: - Auto-redact before copying (Pro)

    /// A new screenshot reaches the clipboard only after the private-info check.
    static var copyWaitsForCheck: Bool {
        Prefs.copyToClipboard && Prefs.autoRedactOnCopy && Prefs.detectPrivateInfo && LicenseManager.shared.isPro
    }

    /// True while an auto-redact copy waits for the index to check this capture.
    func isCopyPending(_ url: URL) -> Bool { pendingCopies.contains(url) }

    private func finishPendingCopy(_ url: URL) {
        guard pendingCopies.remove(url) != nil else { return }
        // Trashed while "Checking…": don't swap the user's clipboard for a dead file URL.
        guard FileManager.default.fileExists(atPath: url.path) else {
            editAfterCheck.remove(url)
            return
        }
        defer { if editAfterCheck.remove(url) != nil { edit(url) } }
        let items = CaptureIndex.shared.privateItems(for: url)
        if !items.isEmpty {
            // Never copy what the user asked to have hidden.
            guard EditorModel.applyRedactions(to: url, items: items) else {
                Toast.show("Couldn't redact the capture, so it wasn't copied", symbol: "exclamationmark.triangle", style: .warning)
                return
            }
            Usage.bump(.autoRedact)
        }
        copyImage(url, toast: false)
        NotificationCenter.default.post(name: Self.captureCopied, object: url, userInfo: ["redactedCount": items.count])
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openSaveFolder() {
        NSWorkspace.shared.open(Prefs.saveDirURL)
    }

    func openHistory(focusSearch: Bool = false) {
        HistoryWindowController.shared.show(focusSearch: focusSearch)
    }

    func copyPath(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url.path, forType: .string)
        Toast.show("Path copied")
    }

    func trash(_ url: URL) { trash([url]) }

    /// Recents keep the paths (they list only files that exist), so Undo puts a capture back in its place.
    func trash(_ urls: [URL]) {
        NSWorkspace.shared.recycle(urls) { moved, _ in
            DispatchQueue.main.async {
                for url in moved.keys {
                    NotificationCenter.default.post(name: Self.capturesChanged, object: url)
                }
                guard !moved.isEmpty else {
                    Toast.show("Couldn't move to Trash", symbol: "exclamationmark.triangle", style: .warning)
                    return
                }
                Toast.show("Moved to Trash", symbol: "trash", action: Toast.Action(title: "Undo") {
                    Self.putBack(moved)
                })
            }
        }
    }

    /// Undo for Move to Trash: `moved` maps each original location to its file in the Trash.
    private static func putBack(_ moved: [URL: URL]) {
        var failed = false
        for (original, trashed) in moved {
            do {
                try FileManager.default.moveItem(at: trashed, to: original)
                NotificationCenter.default.post(name: capturesChanged, object: original)
            } catch {
                failed = true
            }
        }
        if failed { Toast.show("Couldn't put the capture back", symbol: "exclamationmark.triangle", style: .warning) }
    }

    // MARK: - Housekeeping

    /// Trash captures older than the configured age. Only files SnapBar tagged
    /// when it created them qualify; matching on the name prefix alone also
    /// swept up the user's own ⇧⌘4 screenshots, which macOS names identically.
    func runAutoCleanup() {
        let days = Prefs.autoCleanupDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let dir = Prefs.saveDirURL

        DispatchQueue.global(qos: .utility).async {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )) ?? []
            let old = urls.filter { url in
                guard CaptureTag.isMarked(url) else { return false }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? Date()
                return date < cutoff
            }
            guard !old.isEmpty else { return }
            // Untag before trashing: Finder's Put Back keeps the xattr and the old
            // mtime, so a restored capture would otherwise be trashed again next run.
            old.forEach(CaptureTag.unmark)
            DispatchQueue.main.async {
                NSWorkspace.shared.recycle(old) { moved, _ in
                    DispatchQueue.main.async {
                        let failed = old.filter { moved[$0] == nil }
                        failed.forEach(CaptureTag.mark)
                        if !moved.isEmpty {
                            NotificationCenter.default.post(name: Self.capturesChanged, object: nil)
                        }
                        if !failed.isEmpty {
                            let count = failed.count == 1 ? "1 old capture" : "\(failed.count) old captures"
                            Toast.show("Couldn't move \(count) to the Trash", symbol: "exclamationmark.triangle", style: .warning)
                        }
                    }
                }
            }
        }
    }

    /// Once a day, see if a newer release is out (GitHub is the update channel).
    func checkForUpdatesIfDue() {
        guard Prefs.autoCheckUpdates else { return }
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 86_400 * 0.9 else { return }

        let url = URL(string: "https://api.github.com/repos/ivanegerev/snapbar/releases/latest")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String else { return }
            // Only a real answer uses up the day; a launch with no network retries on the next tick.
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            let remote = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let local = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            guard Self.version(remote, isNewerThan: local) else { return }
            DispatchQueue.main.async {
                self.availableUpdate = remote
                Toast.show("SnapBar \(remote) is available", symbol: "arrow.down.circle", action: Toast.Action(title: "Download") {
                    NSWorkspace.shared.open(Self.releasesURL)
                })
            }
        }.resume()
    }

    private static func version(_ a: String, isNewerThan b: String) -> Bool {
        let av = a.split(separator: ".").compactMap { Int($0) }
        let bv = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    func clearRecents() {
        Recents.clear()
        recents = []
    }

    /// The standard About panel; version, build and copyright come from Info.plist.
    func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let plain: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: centered,
        ]
        let credits = NSMutableAttributedString(string: "No account. No cloud. No analytics.\n", attributes: plain)
        let links = [
            ("Website", "https://ivanegerev.github.io/snapbar/"),
            ("Support", "mailto:ivanegerev@icloud.com"),
            ("Source", "https://github.com/ivanegerev/snapbar"),
        ]
        for (i, (title, link)) in links.enumerated() {
            if i > 0 { credits.append(NSAttributedString(string: " · ", attributes: plain)) }
            var attributes = plain
            attributes[.link] = URL(string: link)
            credits.append(NSAttributedString(string: title, attributes: attributes))
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "SnapBar", .credits: credits])
    }

    // MARK: - Desktop icons (popular for clean recordings)

    func toggleDesktopIcons() {
        let hide = !desktopIconsHidden
        let write = Process()
        write.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        write.arguments = ["write", "com.apple.finder", "CreateDesktop", "-bool", hide ? "false" : "true"]
        write.terminationHandler = { _ in
            let kill = Process()
            kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            kill.arguments = ["Finder"]
            try? kill.run()
        }
        try? write.run()
        desktopIconsHidden = hide
    }

    private static func readDesktopIconsHidden() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["read", "com.apple.finder", "CreateDesktop"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do { try proc.run() } catch { return false }
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return out == "0" || out == "false"
    }

    // MARK: - Pro gating

    /// The first Pro use starts the trial; a locked feature opens the Pro window naming it.
    @discardableResult
    func requirePro(_ feature: ProFeature? = nil) -> Bool {
        LicenseManager.shared.startTrialIfNeeded()
        if LicenseManager.shared.isPro { return true }
        UpgradeWindowController.shared.show(feature: feature)
        return false
    }

    // MARK: - Thumbnails for the Recent menu

    private static func isMovie(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mov" }

    /// Movies get a poster frame, large enough for the floating thumbnail too.
    func thumbnail(for url: URL) -> NSImage? {
        if let cached = thumbCache[url] { return cached }
        let cg: CGImage?
        if Self.isMovie(url) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 600, height: 600)
            cg = try? generator.copyCGImage(at: .zero, actualTime: nil)
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 200,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            cg = nil
        }
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: .zero)
        thumbCache[url] = image
        return image
    }
}

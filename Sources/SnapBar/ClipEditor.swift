import SwiftUI
import AVKit
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Editor window for screen recordings: QuickTime-style trimming via
/// AVPlayerView, passthrough export (no re-encode), and GIF export (Pro).
final class ClipEditorModel {
    let url: URL
    let player: AVPlayer
    weak var playerView: AVPlayerView?
    var onChange: (() -> Void)?

    var isTrimming = false { didSet { onChange?() } }
    var hasTrim = false { didSet { onChange?() } }
    var isExporting = false { didSet { onChange?() } }
    var info = "" { didSet { onChange?() } }
    /// The saved file for the current trim, so Copy and Share don't write it twice.
    private(set) var trimmedCopy: URL? { didSet { onChange?() } }
    private(set) var duration: Double = 0
    private(set) var naturalSize: CGSize = .zero

    /// A trim with no saved file yet: the only time Save is shown.
    var needsSave: Bool { hasTrim && trimmedCopy == nil }

    init(url: URL) {
        self.url = url
        self.player = AVPlayer(url: url)
        loadInfo()
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func loadInfo() {
        let asset = AVAsset(url: url)
        Task { @MainActor in
            let duration = (try? await asset.load(.duration)) ?? .zero
            self.duration = CMTimeGetSeconds(duration)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let loaded = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
                naturalSize = CGSize(width: abs(r.width), height: abs(r.height))
            }
            var parts = [Self.clock(self.duration)]
            if let bytes = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64 {
                parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            }
            info = parts.joined(separator: " · ")
        }
    }

    // MARK: - Trim

    func beginTrim() {
        guard let pv = playerView else { return }
        guard pv.canBeginTrimming else {
            Toast.show("This clip can't be trimmed", symbol: "exclamationmark.triangle.fill", style: .warning)
            return
        }
        player.pause()
        isTrimming = true
        pv.beginTrimming { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTrimming = false
                if result == .okButton {
                    self.trimmedCopy = nil
                    self.hasTrim = self.exportRange != nil
                }
            }
        }
    }

    /// The selected range after trimming, or nil for the whole clip.
    private var exportRange: CMTimeRange? {
        guard let item = player.currentItem else { return nil }
        let duration = item.asset.duration
        var start = CMTime.zero
        var end = duration
        if item.reversePlaybackEndTime.isValid, item.reversePlaybackEndTime > .zero {
            start = item.reversePlaybackEndTime
        }
        if item.forwardPlaybackEndTime.isValid, item.forwardPlaybackEndTime < duration {
            end = item.forwardPlaybackEndTime
        }
        guard start > .zero || end < duration else { return nil }
        guard end > start else { return nil }
        return CMTimeRange(start: start, end: end)
    }

    var trimmedDuration: Double? {
        hasTrim ? exportRange.map { CMTimeGetSeconds($0.duration) } : nil
    }

    /// Default destination: "<original name> trimmed.mov", uniquified.
    func defaultSaveURL() -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var dest = dir.appendingPathComponent("\(base) trimmed.mov")
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent("\(base) trimmed (\(counter)).mov")
            counter += 1
        }
        return dest
    }

    /// The file Copy and Share hand out: the clip, or with a trim pending its
    /// trimmed copy, saved first if it isn't yet. Nil if that save failed.
    func withShareableFile(_ body: @escaping (URL?) -> Void) {
        guard hasTrim else { return body(url) }
        if let saved = trimmedCopy, FileManager.default.fileExists(atPath: saved.path) { return body(saved) }
        saveTrimmed(to: defaultSaveURL(), completion: body)
    }

    func saveTrimmed(to dest: URL, completion: ((URL?) -> Void)? = nil) {
        guard let item = player.currentItem,
              let export = AVAssetExportSession(asset: item.asset, presetName: AVAssetExportPresetPassthrough)
        else {
            Toast.show("Export failed", symbol: "exclamationmark.triangle.fill", style: .warning)
            completion?(nil)
            return
        }
        let tmp = Prefs.replacementTempURL(for: dest)
        let range = exportRange
        export.outputFileType = .mov
        export.outputURL = tmp
        if let range { export.timeRange = range }

        isExporting = true
        export.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                self?.isExporting = false
                if Self.moveIntoPlace(tmp, at: dest, succeeded: export.status == .completed) {
                    if let self, dest.resolvingSymlinksInPath() == self.url.resolvingSymlinksInPath() {
                        // The source was just replaced: reload so playback and the next trim use the new file.
                        self.player.replaceCurrentItem(with: AVPlayerItem(url: self.url))
                        self.trimmedCopy = nil
                        self.hasTrim = false
                        self.loadInfo()
                    } else if range != nil {
                        self?.trimmedCopy = dest
                    }
                    Recents.add(dest)
                    NotificationCenter.default.post(name: AppServices.capturesChanged, object: dest)
                    completion?(dest)
                } else {
                    Toast.show("Export failed", symbol: "exclamationmark.triangle.fill", style: .warning)
                    completion?(nil)
                }
            }
        }
    }

    /// Exports are written to a hidden file beside `dest` and only swapped in
    /// once they succeed, so a failed export never costs the existing file
    /// (which may be the very clip being edited).
    private static func moveIntoPlace(_ tmp: URL, at dest: URL, succeeded: Bool) -> Bool {
        if succeeded {
            do {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
                return true
            } catch {}
        }
        try? FileManager.default.removeItem(at: tmp)
        return false
    }

    // MARK: - GIF export

    static let gifWidths = [480, 640]
    static let gifRates = [10, 15]

    func gifFrames(fps: Int) -> (count: Int, step: Double) {
        let length = trimmedDuration ?? duration
        let count = max(Int(length * Double(fps)), 1)
        return count > 150 ? (150, length / 150) : (count, 1 / Double(fps)) // cap file size on long clips
    }

    /// Frames fit a width × width box, matching the generator's maximumSize.
    func gifSize(width: Int) -> CGSize {
        let scale = min(1, CGFloat(width) / max(naturalSize.width, naturalSize.height, 1))
        return CGSize(width: (naturalSize.width * scale).rounded(), height: (naturalSize.height * scale).rounded())
    }

    func exportGIF(to dest: URL, width: Int, fps: Int) {
        isExporting = true
        let asset = AVAsset(url: url)
        let startSec = exportRange.map { CMTimeGetSeconds($0.start) } ?? 0
        let (frameCount, step) = gifFrames(fps: fps)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tmp = Prefs.replacementTempURL(for: dest)
            guard let destination = CGImageDestinationCreateWithURL(
                tmp as CFURL, UTType.gif.identifier as CFString, frameCount, nil
            ) else {
                DispatchQueue.main.async {
                    self?.isExporting = false
                    Toast.show("GIF export failed", symbol: "exclamationmark.triangle.fill", style: .warning)
                }
                return
            }
            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ] as CFDictionary)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            // ImageIO's GIF encoder holds every frame until Finalize, so frames x size sets peak memory
            // (240 x 960px measured ~1.5 GB, 150 x 640px ~0.45 GB).
            generator.maximumSize = CGSize(width: width, height: width)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.03, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.03, preferredTimescale: 600)

            let frameProps = [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: step]
            ] as CFDictionary

            for i in 0..<frameCount {
                autoreleasepool {
                    let t = CMTime(seconds: startSec + Double(i) * step, preferredTimescale: 600)
                    if let cg = try? generator.copyCGImage(at: t, actualTime: nil) {
                        CGImageDestinationAddImage(destination, cg, frameProps)
                    }
                }
            }
            let ok = Self.moveIntoPlace(tmp, at: dest, succeeded: CGImageDestinationFinalize(destination))

            DispatchQueue.main.async {
                self?.isExporting = false
                if ok {
                    Usage.bump(.gif)
                    Recents.add(dest)
                    NotificationCenter.default.post(name: AppServices.capturesChanged, object: dest)
                    NSWorkspace.shared.activateFileViewerSelecting([dest])
                } else {
                    Toast.show("GIF export failed", symbol: "exclamationmark.triangle.fill", style: .warning)
                }
            }
        }
    }
}

// MARK: - GIF sheet

private struct GIFOptionsView: View {
    let model: ClipEditorModel
    let onCancel: () -> Void
    let onExport: (_ width: Int, _ fps: Int) -> Void
    @State private var width = 640
    @State private var fps = 10

    var body: some View {
        let size = model.gifSize(width: width)
        VStack(alignment: .leading, spacing: 16) {
            Form {
                Picker("Width:", selection: $width) {
                    ForEach(ClipEditorModel.gifWidths, id: \.self) { Text("\($0) px").tag($0) }
                }
                Picker("Frame rate:", selection: $fps) {
                    ForEach(ClipEditorModel.gifRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
            }
            Text("About \(model.gifFrames(fps: fps).count) frames at \(Int(size.width)) × \(Int(size.height))")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Export…") { onExport(width, fps) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - Window controller

private extension NSToolbarItem.Identifier {
    static let clipTrim = Self("clipTrim")
    static let clipExport = Self("clipExport")
    static let clipCopy = Self("clipCopy")
    static let clipShare = Self("clipShare")
    static let clipSave = Self("clipSave")
}

/// Routes ⌘T and ⌘S here, ahead of the main menu, so they work whatever menus are installed.
private final class ClipWindow: NSWindow {
    var onCommandKey: ((String) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(), onCommandKey?(key) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class ClipEditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSToolbarItemValidation, NSMenuItemValidation, NSSharingServicePickerToolbarItemDelegate {
    private static var controllers: [ClipEditorWindowController] = []

    private let model: ClipEditorModel

    static func open(_ url: URL) {
        // Two windows on one clip would trim and save it independently.
        if let open = controllers.first(where: { $0.model.url.standardizedFileURL == url.standardizedFileURL }) {
            NSApp.activate(ignoringOtherApps: true)
            open.showWindow(nil)
            return
        }
        let controller = ClipEditorWindowController(url: url)
        controllers.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
    }

    private init(url: URL) {
        model = ClipEditorModel(url: url)
        let playerView = AVPlayerView()
        playerView.player = model.player
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false
        model.playerView = playerView

        let window = ClipWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = url.lastPathComponent
        window.representedURL = url
        window.contentView = playerView
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        if let visible = NSScreen.main?.visibleFrame.size {
            var frame = window.frame
            frame.size = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
            window.setFrame(frame, display: false)
        }
        window.center()
        window.initialFirstResponder = playerView // Space plays and pauses
        super.init(window: window)

        window.delegate = self
        window.onCommandKey = { [weak self] key in
            guard let self else { return false }
            switch key {
            case "t": self.trim(nil); return true
            case "s" where self.model.needsSave && !self.model.isExporting: self.saveDocument(nil); return true
            default: return false
            }
        }
        // Unique per window: toolbars that share an identifier mirror each other's items.
        let toolbar = NSToolbar(identifier: "ClipEditor.\(UUID().uuidString)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        model.onChange = { [weak self] in self?.modelChanged() }
        modelChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        model.player.pause()
        Self.controllers.removeAll { $0 === self }
    }

    private func modelChanged() {
        var subtitle = model.info
        if let trimmed = model.trimmedDuration { subtitle += " · Trimmed to \(ClipEditorModel.clock(trimmed))" }
        if model.isExporting { subtitle += " · Exporting…" }
        window?.subtitle = subtitle

        // Save exists only while there is something to save; it is never shown disabled.
        guard let toolbar = window?.toolbar else { return }
        let saveIndex = toolbar.items.firstIndex { $0.itemIdentifier == .clipSave }
        if model.needsSave, saveIndex == nil {
            toolbar.insertItem(withItemIdentifier: .clipSave, at: toolbar.items.count)
        } else if !model.needsSave, let saveIndex {
            toolbar.removeItem(at: saveIndex)
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.clipTrim, .clipExport, .clipCopy, .clipShare, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.clipSave]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .clipTrim:
            return button(id, "Trim", "timeline.selection", "Trim (⌘T)", #selector(trim(_:)))
        case .clipCopy:
            return button(id, "Copy", "doc.on.doc", "Copy (⌘C)", #selector(copy(_:)))
        case .clipExport:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Export"
            item.toolTip = "Export"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Export")
            let menu = NSMenu()
            for (title, action) in [("Movie…", #selector(exportMovie(_:))), ("GIF…", #selector(exportGIF(_:))),
                                    ("Show in Finder", #selector(showInFinder(_:)))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            item.menu = menu
            return item
        case .clipShare:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.label = "Share"
            item.toolTip = "Share"
            item.delegate = self
            return item
        case .clipSave:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Save"
            item.toolTip = "Save a trimmed copy next to the original (⌘S)"
            if #available(macOS 26, *) {
                item.title = "Save"
                item.isBordered = true
                item.style = .prominent
                item.target = self
                item.action = #selector(saveDocument(_:))
            } else {
                let save = NSButton(title: "Save", target: self, action: #selector(saveDocument(_:)))
                save.bezelColor = .controlAccentColor
                item.view = save
            }
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String,
                        _ help: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = help
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
        return item
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.itemIdentifier == .clipTrim ? !model.isTrimming && !model.isExporting : !model.isExporting
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(exportGIF(_:)) {
            // Unlicensed users see the Pro tag, trial included.
            let tagged = !LicenseManager.shared.hasLicense
            if #available(macOS 14, *) {
                menuItem.badge = tagged ? NSMenuItemBadge(string: "Pro") : nil
            } else {
                menuItem.title = tagged ? "GIF… (Pro)" : "GIF…"
            }
        }
        switch menuItem.action {
        case #selector(saveDocument(_:)): return model.needsSave && !model.isExporting
        case #selector(showInFinder(_:)): return true
        default: return !model.isExporting
        }
    }

    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        guard model.hasTrim else { return [model.url] }
        // A pending trim is saved only once a service asks for the file.
        let provider = NSItemProvider()
        provider.suggestedName = model.url.deletingPathExtension().lastPathComponent + " trimmed"
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.quickTimeMovie.identifier, fileOptions: [], visibility: .all
        ) { [weak model] done in
            DispatchQueue.main.async {
                guard let model else { return done(nil, false, CocoaError(.fileWriteUnknown)) }
                model.withShareableFile { url in done(url, false, url == nil ? CocoaError(.fileWriteUnknown) : nil) }
            }
            return nil
        }
        return [provider]
    }

    // MARK: Actions

    @objc func trim(_ sender: Any?) {
        guard !model.isTrimming, !model.isExporting else { return }
        model.beginTrim()
    }

    @objc func copy(_ sender: Any?) {
        guard !model.isExporting else { return }
        model.withShareableFile { url in
            guard let url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            Toast.show("Copied")
        }
    }

    @objc func saveDocument(_ sender: Any?) {
        guard model.needsSave, !model.isExporting else { return }
        model.saveTrimmed(to: model.defaultSaveURL())
    }

    @objc private func exportMovie(_ sender: Any?) {
        guard let window else { return }
        let base = model.url.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = model.hasTrim ? "\(base) trimmed.mov" : "\(base).mov"
        panel.directoryURL = model.url.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let dest = panel.url { self?.model.saveTrimmed(to: dest) }
        }
    }

    @objc private func exportGIF(_ sender: Any?) {
        guard let window, AppServices.shared.requirePro(.gif) else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.contentViewController = NSHostingController(rootView: GIFOptionsView(
            model: model,
            onCancel: { [weak window, weak sheet] in if let sheet { window?.endSheet(sheet) } },
            onExport: { [weak self, weak window, weak sheet] width, fps in
                if let sheet { window?.endSheet(sheet) }
                self?.chooseGIFDestination(width: width, fps: fps)
            }
        ))
        window.beginSheet(sheet)
    }

    private func chooseGIFDestination(width: Int, fps: Int) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gif]
        panel.nameFieldStringValue = model.url.deletingPathExtension().lastPathComponent + ".gif"
        panel.directoryURL = Prefs.saveDirURL
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let dest = panel.url { self?.model.exportGIF(to: dest, width: width, fps: fps) }
        }
    }

    @objc private func showInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([model.url])
    }
}

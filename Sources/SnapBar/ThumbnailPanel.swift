import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI

/// Floating thumbnail shown bottom-right after a capture. Click edits, drag it
/// into another app, two-finger swipe right dismisses. Up to three stack, newest
/// at the bottom. Hover pauses auto-dismiss.
final class ThumbnailPanel: NSPanel, NSSharingServicePickerDelegate {
    /// Oldest first.
    private static var panels: [ThumbnailPanel] = []
    private static var screen: NSScreen?
    private static var hiddenForCapture = false
    private static let margin: CGFloat = 16

    static func show(for url: URL, services: AppServices) {
        if panels.count >= 3 { panels.first?.dismiss() }
        let mouse = NSEvent.mouseLocation
        screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main

        let panel = ThumbnailPanel(url: url, services: services)
        panels.append(panel)
        layout(animated: true)
        // A still taken during a recording waits for restoreAfterCapture() so it stays out of the video.
        guard !hiddenForCapture else { return }

        let target = panel.frame
        if !reduceMotion { panel.setFrame(target.offsetBy(dx: 40, dy: 0), display: false) }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        panel.scheduleDismiss()
    }

    /// Orders thumbnails out at once, no fade, so a capture or recording starting now can't catch them.
    static func hideAllForCapture() {
        hiddenForCapture = true
        for panel in NSApp.windows.compactMap({ $0 as? ThumbnailPanel }) {
            panel.dismissTimer?.invalidate()
            panel.orderOut(nil)
        }
    }

    /// Brings thumbnails back after a capture, including a cancelled one.
    static func restoreAfterCapture() {
        guard hiddenForCapture else { return }
        hiddenForCapture = false
        for panel in panels {
            panel.orderFrontRegardless()
            panel.scheduleDismiss()
        }
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Stacks the panels up from the bottom-right corner of the screen the pointer was on.
    private static func layout(animated: Bool) {
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var y = visible.minY + margin
        let frames = panels.reversed().map { panel -> (ThumbnailPanel, NSRect) in
            let height = panel.host.fittingSize.height
            let frame = NSRect(x: visible.maxX - margin - ThumbnailModel.width, y: y, width: ThumbnailModel.width, height: height)
            y = frame.maxY + 8
            return (panel, frame)
        }
        guard animated, !reduceMotion else {
            frames.forEach { $0.0.setFrame($0.1, display: true) }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            for (panel, frame) in frames {
                if panel.isVisible { panel.animator().setFrame(frame, display: true) } else { panel.setFrame(frame, display: true) }
            }
        }
    }

    private let url: URL
    private let services: AppServices
    private let model: ThumbnailModel
    private var host: NSHostingView<ThumbnailView>!
    private var dismissTimer: Timer?
    private var hovering = false
    private var swipeX: CGFloat = 0
    private var observers: [NSObjectProtocol] = []
    private var modelChange: AnyCancellable?
    private var picker: NSSharingServicePicker?
    /// The pasteboard state SnapBar last wrote for this capture; Redact re-copies only while it still matches.
    private var ourChangeCount: Int?
    /// The file's bytes before Redact, so Undo can write them back. Memory only, gone when the panel closes.
    private var originalBytes: Data?

    private init(url: URL, services: AppServices) {
        self.url = url
        self.services = services
        model = ThumbnailModel(url: url, services: services)
        if model.copied { ourChangeCount = NSPasteboard.general.changeCount }

        super.init(contentRect: NSRect(x: 0, y: 0, width: ThumbnailModel.width, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        let actions = ThumbnailView.Actions(
            edit: { [weak self] in self?.edit() },
            pin: { services.pin(url) },
            copy: { [weak self] in self?.copyCapture() },
            share: { [weak self] in self?.share() },
            trash: { [weak self] in self?.trash() },
            redact: { [weak self] in self?.redact() },
            undo: { [weak self] in self?.undoRedaction() },
            ignore: { [weak self] in self?.ignore() },
            hover: { [weak self] inside in self?.hover(inside) }
        )
        host = NSHostingView(rootView: ThumbnailView(model: model, actions: actions))
        host.frame.size = host.fittingSize
        setContentSize(host.frame.size)
        contentView = FloatingMaterial.wrap(host, material: .popover, cornerRadius: 12)

        // The private-info row and a wrapping caption change the height; restack once SwiftUI has laid out.
        modelChange = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                guard let self, Self.panels.contains(where: { $0 === self }),
                      abs(self.host.fittingSize.height - self.frame.height) > 0.5 else { return }
                Self.layout(animated: true)
                self.invalidateShadow()
            }
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: CaptureIndex.didFindPrivateInfo, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL,
                  self.model.redaction == .none, Prefs.detectPrivateInfo else { return }
            self.model.items = CaptureIndex.shared.privateItems(for: url)
            self.scheduleDismiss()
        })
        observers.append(center.addObserver(forName: AppServices.captureCopied, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL else { return }
            self.model.pending = false
            self.model.copied = true
            self.ourChangeCount = NSPasteboard.general.changeCount
            // Auto-redact already barred the file; show it and drop the row so Redact can't run twice.
            if (note.userInfo?["redactedCount"] as? Int ?? 0) > 0 {
                self.model.items = []
                self.model.image = NSImage(contentsOf: url)
            }
        })
        observers.append(center.addObserver(forName: CaptureIndex.didUpdate, object: nil, queue: .main) { [weak self] note in
            guard let self, self.model.pending, (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL else { return }
            // After AppServices has had its turn: a failed auto-redact copy never posts captureCopied.
            DispatchQueue.main.async {
                if !self.services.isCopyPending(url) { self.model.pending = false }
            }
        })
        if Prefs.detectPrivateInfo { model.items = CaptureIndex.shared.privateItems(for: url) }
    }

    // Becomes key on click without activating SnapBar, so its keyboard shortcuts work.
    override var canBecomeKey: Bool { true }

    override func close() {
        dismissTimer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        modelChange = nil
        originalBytes = nil
        super.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.keyCode {
        case 8: copyCapture()  // C
        case 51: trash()    // ⌫
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            switch event.keyCode {
            case 36, 76: edit()     // Return, Enter
            case 51, 117: trash()   // ⌫, ⌦
            case 53: dismiss()      // Esc
            default: super.sendEvent(event)
            }
        case .scrollWheel where event.momentumPhase.isEmpty && !event.phase.isEmpty:
            // A trackpad swipe has phases; a mouse wheel and a mouse drag-out don't, so neither dismisses.
            if event.phase == .began { swipeX = 0 }
            // With natural scrolling the deltas already follow the fingers.
            swipeX += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            if event.phase == .ended, swipeX > 60 {
                swipeAway()
            } else {
                super.sendEvent(event)
            }
        default:
            super.sendEvent(event)
        }
    }

    // MARK: - Actions

    private func edit() {
        dismiss()
        if model.isMovie { services.editClip(url) } else { services.annotate(url) }
    }

    private func copyCapture() {
        services.copyImage(url, toast: false)
        ourChangeCount = NSPasteboard.general.changeCount
        model.pending = false
        model.copied = true
    }

    private func share() {
        dismissTimer?.invalidate()
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        self.picker = picker
        guard let view = contentView else { return }
        // Anchor at the click; a keyboard or VoiceOver share opens by the footer's right end.
        let point = NSApp.currentEvent.flatMap { $0.window === self && $0.type == .leftMouseUp ? $0.locationInWindow : nil }
            ?? NSPoint(x: frame.width - 56, y: 16)
        picker.show(relativeTo: NSRect(origin: view.convert(point, from: nil), size: .zero), of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        picker = nil
        scheduleDismiss()
    }

    private func trash() {
        services.trash(url)
        dismiss()
    }

    /// Plays the bar motion, then writes the bars into the file.
    private func redact() {
        guard model.redaction == .none, !model.items.isEmpty,
              let original = try? Data(contentsOf: url) else { return }
        let items = model.items
        model.redaction = .barring
        let motion = Self.reduceMotion ? 0 : 0.2 + min(Double(items.count - 1) * 0.04, 0.4)
        DispatchQueue.main.asyncAfter(deadline: .now() + motion) { [weak self] in
            guard let self else { return }
            guard EditorModel.applyRedactions(to: self.url, items: items) else {
                // HEIC and PDF can't be barred in place; the editor's Redact saves a .png beside them.
                self.model.redaction = .none
                self.edit()
                return
            }
            self.originalBytes = original
            self.model.redaction = .done
            self.model.image = NSImage(contentsOf: self.url)
            self.recopyIfStillOurs()
        }
    }

    private func undoRedaction() {
        guard let original = originalBytes else { return }
        do {
            // In place, not atomic, so the file keeps its CaptureTag xattr.
            try original.write(to: url)
        } catch {
            Toast.show("Couldn't undo the redaction", style: .warning)
            return
        }
        originalBytes = nil
        model.redaction = .none
        model.image = NSImage(contentsOf: url)
        recopyIfStillOurs()
        NotificationCenter.default.post(name: AppServices.capturesChanged, object: url)
    }

    private func recopyIfStillOurs() {
        guard NSPasteboard.general.changeCount == ourChangeCount else { return }
        services.copyImage(url, toast: false)
        ourChangeCount = NSPasteboard.general.changeCount
    }

    private func ignore() {
        CaptureIndex.shared.ignorePrivateItems(for: url)
        model.items = []
    }

    // MARK: - Dismissal

    private func hover(_ inside: Bool) {
        hovering = inside
        if inside { dismissTimer?.invalidate() } else { scheduleDismiss() }
    }

    /// 7s, or 12s while the private-info row is showing.
    private func scheduleDismiss() {
        dismissTimer?.invalidate()
        guard !hovering, !Self.hiddenForCapture, picker == nil else { return }
        dismissTimer = Timer.scheduledTimer(withTimeInterval: model.items.isEmpty ? 7 : 12, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
    }

    private func leaveStack() -> Bool {
        dismissTimer?.invalidate()
        guard Self.panels.contains(where: { $0 === self }) else { return false }
        Self.panels.removeAll { $0 === self }
        Self.layout(animated: true)
        return true
    }

    private func dismiss() {
        guard leaveStack() else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.close()
        })
    }

    private func swipeAway() {
        guard leaveStack() else { return }
        let reduce = Self.reduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            if !reduce { animator().setFrame(frame.offsetBy(dx: frame.width + Self.margin, dy: 0), display: true) }
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.close()
        })
    }
}

private final class ThumbnailModel: ObservableObject {
    enum Redaction { case none, barring, done }

    static let width: CGFloat = 264
    static let imageWidth: CGFloat = 252

    let url: URL
    let isMovie: Bool
    let imageHeight: CGFloat
    let pixelSize: (width: Int, height: Int)?
    let fileSize: String
    let coach: Bool
    @Published var image: NSImage?
    @Published var duration: String?
    @Published var copied: Bool
    @Published var pending: Bool
    @Published var items: [PrivateItem] = []
    @Published var redaction = Redaction.none

    init(url: URL, services: AppServices) {
        self.url = url
        isMovie = url.pathExtension.lowercased() == "mov"
        let image = isMovie ? services.thumbnail(for: url) : NSImage(contentsOf: url)
        let pending = services.isCopyPending(url)
        let copied = !isMovie && Prefs.copyToClipboard && !pending
        self.image = image
        self.pending = pending
        self.copied = copied

        if !isMovie, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            pixelSize = (w, h)
        } else {
            pixelSize = nil
        }
        let size = image?.size ?? .zero
        let aspect = size.width > 0 && size.height > 0 ? size.height / size.width : 9.0 / 16
        imageHeight = min(max(Self.imageWidth * aspect, 80), 180)

        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        fileSize = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)

        coach = copied && !UserDefaults.standard.bool(forKey: "thumbnailCoachShown")
        if coach { UserDefaults.standard.set(true, forKey: "thumbnailCoachShown") }

        if isMovie {
            Task { @MainActor [weak self] in
                guard let time = try? await AVURLAsset(url: url).load(.duration), time.seconds.isFinite else { return }
                let s = Int(time.seconds.rounded())
                self?.duration = String(format: "%d:%02d", s / 60, s % 60)
            }
        }
    }

    var dimensions: String {
        pixelSize.map { "\($0.width) × \($0.height)" } ?? ""
    }

    var caption: String {
        if isMovie { return [duration, fileSize, copied ? "Copied" : nil].compactMap { $0 }.joined(separator: " · ") }
        if pending { return "Checking…" }
        if coach { return "Copied. Drag into any app, or click to edit." }
        return [dimensions, copied ? "Copied" : "Saved to \(Prefs.saveDirURL.lastPathComponent)"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var accessibilityLabel: String {
        if isMovie { return "Recording, \(caption)" }
        let status = pending ? "checking" : copied ? "copied" : "saved to \(Prefs.saveDirURL.lastPathComponent)"
        guard let pixelSize else { return "Screenshot, \(status)" }
        return "Screenshot, \(pixelSize.width) by \(pixelSize.height) pixels, \(status)"
    }

    var privateText: String {
        let n = items.count
        if redaction == .done { return n == 1 ? "1 item redacted" : "\(n) items redacted" }
        return n == 1 ? "1 item looks private" : "\(n) items look private"
    }
}

private struct ThumbnailView: View {
    struct Actions {
        let edit, pin, copy, share, trash, redact, undo, ignore: () -> Void
        let hover: (Bool) -> Void
    }

    @ObservedObject var model: ThumbnailModel
    let actions: Actions

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            imageArea
                .padding([.top, .horizontal], 6)
            if !model.items.isEmpty {
                privateRow
            }
            footer
        }
        .frame(width: ThumbnailModel.width)
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
        .onHover(perform: actions.hover)
    }

    private var editTitle: String { model.isMovie ? "Trim" : "Edit" }

    private var imageArea: some View {
        Group {
            if let image = model.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        if model.redaction != .done {
                            GeometryReader { geo in
                                ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
                                    FoundBox(box: item.box, index: index, barred: model.redaction == .barring, size: geo.size)
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: model.isMovie ? "film" : "photo")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: ThumbnailModel.imageWidth, height: model.imageHeight)
        .contentShape(Rectangle())
        .onTapGesture(perform: actions.edit)
        .onDrag {
            NSItemProvider(contentsOf: model.url) ?? NSItemProvider()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityActions {
            Button(editTitle, action: actions.edit)
            if !model.isMovie { Button("Pin", action: actions.pin) }
            Button("Copy", action: actions.copy)
            Button("Share", action: actions.share)
            Button("Move to Trash", action: actions.trash)
            if !model.items.isEmpty && model.redaction == .none { Button("Redact", action: actions.redact) }
        }
    }

    private var privateRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.slash")
                .foregroundStyle(.secondary)
            Text(model.privateText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if model.redaction == .done {
                Button("Undo", action: actions.undo)
                    .buttonStyle(.borderless)
            } else {
                Button("Redact", action: actions.redact)
                    .buttonStyle(.borderedProminent)
                Button("Ignore", action: actions.ignore)
                    .buttonStyle(.borderless)
            }
        }
        .font(.caption)
        .controlSize(.small)
        .disabled(model.redaction == .barring)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Text(model.caption)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            FooterButton(symbol: model.isMovie ? "timeline.selection" : "pencil.tip.crop.circle",
                         label: editTitle, help: "\(editTitle) (Return)", action: actions.edit)
            if !model.isMovie {
                FooterButton(symbol: "pin", label: "Pin", help: "Pin to screen", action: actions.pin)
            }
            FooterButton(symbol: "doc.on.doc", label: "Copy", help: "Copy (⌘C)", action: actions.copy)
            FooterButton(symbol: "square.and.arrow.up", label: "Share", help: "Share", action: actions.share)
            FooterButton(symbol: "trash", label: "Move to Trash", help: "Move to Trash (⌫)", action: actions.trash)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 32)
    }
}

/// One private-info region: a found-yellow chisel swipe, then on Redact a square black bar 2pt larger on every side.
private struct FoundBox: View {
    let box: CGRect
    let index: Int
    let barred: Bool
    let size: CGSize

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rect = CGRect(x: box.minX * size.width, y: box.minY * size.height,
                          width: box.width * size.width, height: box.height * size.height)
            .insetBy(dx: barred ? -2 : 0, dy: barred ? -2 : 0)
        Chisel(slant: barred ? 0 : 1)
            .fill(barred ? Brand.bar : Brand.found.opacity(0.6))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .opacity(shown ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2).delay(min(Double(index) * 0.04, 0.4)), value: barred)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeIn(duration: 0.15)) { shown = true }
            }
            .accessibilityHidden(true)
    }
}

private struct FooterButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(label)
    }
}

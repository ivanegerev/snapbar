import SwiftUI
import AppKit
import Carbon.HIToolbox

/// A field that records one global shortcut. Click (or Space) to record; Esc cancels,
/// Delete sets None, and losing focus cancels. Global hotkeys are suspended meanwhile
/// so the keys being recorded don't fire.
final class ShortcutRecorderView: NSView {
    var shortcut: Shortcut? { didSet { refresh() } }
    /// Returns false to refuse the shortcut, e.g. a duplicate.
    var onChange: ((Shortcut?) -> Bool)?

    private(set) var isRecording = false { didSet { refresh(); noteFocusRingMaskChanged() } }
    private let clearButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear shortcut")
        clearButton.isBordered = false
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.toolTip = "Clear shortcut"
        clearButton.setAccessibilityLabel("Clear shortcut")
        clearButton.target = self
        clearButton.action = #selector(clear)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clearButton)
        NSLayoutConstraint.activate([
            clearButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            clearButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 16),
            clearButton.heightAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 140, height: 24) }

    private var label: (text: String, color: NSColor) {
        if isRecording { return ("Type a shortcut", .secondaryLabelColor) }
        if let shortcut { return (shortcut.displayString, .labelColor) }
        return ("None", .tertiaryLabelColor)
    }

    private func refresh() {
        clearButton.isHidden = shortcut == nil || isRecording
        setAccessibilityValue(label.text)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = isRecording ? 1 : 0.5
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        path.lineWidth = isRecording ? 2 : 1
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()

        let (text, color) = label
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: color,
        ])
        let size = string.size()
        string.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    // MARK: - Recording

    private func startRecording() {
        guard !isRecording else { return }
        window?.makeFirstResponder(self)
        isRecording = true
        ShortcutStore.suspend()
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        ShortcutStore.resume()
    }

    /// Resumes before reporting, so the store re-registers and finds conflicts with live hotkeys.
    private func finish(_ new: Shortcut?) {
        endRecording()
        if onChange?(new) == true { shortcut = new }
    }

    @objc private func clear() { finish(nil) }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) { startRecording() }

    override func keyDown(with event: NSEvent) {
        let keyCode = Int(event.keyCode)
        let bare = event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty
        guard isRecording else {
            if bare && (keyCode == kVK_Space || keyCode == kVK_Return) { startRecording() } else { super.keyDown(with: event) }
            return
        }
        if bare {
            switch keyCode {
            case kVK_Escape: endRecording(); return
            case kVK_Delete, kVK_ForwardDelete: finish(nil); return
            case kVK_Tab: super.keyDown(with: event); return
            default: break
            }
        }
        if let recorded = Shortcut(event: event) { finish(recorded) } else { NSSound.beep() }
    }

    /// ⌘ combinations arrive here before keyDown; take them so the main menu doesn't.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    // MARK: - Losing focus cancels

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        endRecording()
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification, object: window
            )
        }
    }

    @objc private func windowResignedKey() { endRecording() }

    // MARK: - Focus ring and accessibility

    override var focusRingMaskBounds: NSRect { isRecording ? .zero : bounds }

    override func drawFocusRingMask() {
        guard !isRecording else { return }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }

    override func accessibilityPerformPress() -> Bool {
        startRecording()
        return true
    }
}

/// SwiftUI wrapper. `title` is the action's title; VoiceOver reads "<title> shortcut".
struct ShortcutRecorder: NSViewRepresentable {
    let title: String
    let shortcut: Shortcut?
    let onChange: (Shortcut?) -> Bool

    func makeNSView(context: Context) -> ShortcutRecorderView {
        let view = ShortcutRecorderView()
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        return view
    }

    func updateNSView(_ view: ShortcutRecorderView, context: Context) {
        view.shortcut = shortcut
        view.onChange = onChange
        view.setAccessibilityLabel("\(title) shortcut")
        view.toolTip = "Click to record a shortcut for \(title)"
    }
}

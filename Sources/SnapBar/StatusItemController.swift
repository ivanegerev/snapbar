import AppKit
import Combine

/// Owns the menu bar item and its one NSMenu, which left and right click both
/// open. While recording the icon turns into a red dot with a live elapsed timer.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let services: AppServices
    private let menu = NSMenu()
    private var recordingTimer: Timer?
    /// The Stop Recording row of the last built menu, so the timer can update it while open.
    private weak var stopItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    init(services: AppServices) {
        self.services = services
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel("SnapBar")
        updateButton()

        services.$isRecording
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.recordingStateChanged() }
            .store(in: &cancellables)
    }

    // MARK: - Menu

    /// Rebuilt on every open, so shortcuts, recents and license state are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(actionItem(.captureArea))
        menu.addItem(actionItem(.captureWindow))
        menu.addItem(actionItem(.captureScreen))
        let delayed = NSMenu()
        for seconds in [3, 5, 10] {
            delayed.addItem(item("\(seconds) Seconds") { [services] in services.captureScreen(after: seconds) })
        }
        menu.addItem(item("Capture Screen After Delay", symbol: "timer", submenu: delayed))
        menu.addItem(.separator())

        if services.capture.isRecording {
            let stop = actionItem(.recordArea)
            stop.title = "Stop Recording"
            stop.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [Brand.nsRecording]))
            stopItem = stop
            updateElapsed()
            menu.addItem(stop)
        } else {
            let area = actionItem(.recordArea)
            let screen = actionItem(.recordScreen)
            // ⌥ swaps it in while its shortcut is Record Area's plus ⌥; rebound apart, it's a normal row.
            screen.isAlternate = !area.keyEquivalent.isEmpty
                && screen.keyEquivalent == area.keyEquivalent
                && !area.keyEquivalentModifierMask.contains(.option)
                && screen.keyEquivalentModifierMask == area.keyEquivalentModifierMask.union(.option)
            menu.addItem(area)
            menu.addItem(screen)
        }
        menu.addItem(.separator())

        menu.addItem(actionItem(.copyText))
        menu.addItem(actionItem(.pickColor))
        menu.addItem(item("Edit Clipboard Image", symbol: "doc.on.clipboard") { [services] in services.annotateClipboardImage() })
        menu.addItem(.separator())

        menu.addItem(item("Recent", symbol: "clock", submenu: recentMenu()))
        let search = actionItem(.searchCaptures)
        search.title += "…"
        menu.addItem(search)
        menu.addItem(item("Open Captures Folder", symbol: "folder") { [services] in services.openSaveFolder() })
        menu.addItem(.separator())

        let license = LicenseManager.shared
        if !license.hasLicense {
            let pro = item("SnapBar Pro…") { UpgradeWindowController.shared.show() }
            Self.setBadge(license.trialActive ? license.daysLeftText : "Trial ended", on: pro)
            menu.addItem(pro)
        }
        menu.addItem(item("Settings…", key: ",") { SettingsWindowController.shared.show() })
        menu.addItem(item("About SnapBar") { [services] in services.showAbout() })
        let update = services.availableUpdate.map { "Update to SnapBar \($0)…" } ?? "Check for Updates…"
        menu.addItem(item(update) { NSWorkspace.shared.open(AppServices.releasesURL) })
        menu.addItem(item("Quit SnapBar", key: "q") { NSApp.terminate(nil) })
    }

    /// nil (a disabled Recent row) when there's nothing to list.
    private func recentMenu() -> NSMenu? {
        let urls = services.recents.prefix(8)
        guard !urls.isEmpty else { return nil }
        let recent = NSMenu()
        recent.addItem(actionItem(.editLast))
        recent.addItem(actionItem(.pinLast))
        recent.addItem(.separator())
        for url in urls {
            let image = Self.menuThumbnail(services.thumbnail(for: url))
            let copy = item(Self.recentTitle(for: url)) { [services] in services.copyImage(url) }
            copy.image = image
            let reveal = item("Show in Finder") { [services] in services.reveal(url) }
            reveal.image = image
            reveal.keyEquivalentModifierMask = .option
            reveal.isAlternate = true
            recent.addItem(copy)
            recent.addItem(reveal)
        }
        recent.addItem(.separator())
        recent.addItem(item("Clear Recents") { [services] in services.clearRecents() })
        return recent
    }

    /// A row for an Action: its title, symbol and live global shortcut, which macOS draws as glyphs.
    private func actionItem(_ action: Action) -> NSMenuItem {
        let row = item(action.title, symbol: action.symbol) { action.run() }
        if let shortcut = ShortcutStore.shortcut(for: action) {
            row.keyEquivalent = shortcut.menuKeyEquivalent
            row.keyEquivalentModifierMask = shortcut.menuModifierMask
        }
        // Shown during the trial too, so nobody is surprised when it ends.
        if action.proFeature != nil && !LicenseManager.shared.hasLicense { Self.setBadge("Pro", on: row) }
        return row
    }

    private func item(_ title: String, symbol: String? = nil, key: String = "", submenu: NSMenu? = nil,
                      run: (() -> Void)? = nil) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: run == nil ? nil : #selector(chosen(_:)), keyEquivalent: key)
        row.target = self
        row.representedObject = run
        // Alternates are told apart by their masks, so plain rows carry none.
        row.keyEquivalentModifierMask = key.isEmpty ? [] : .command
        if let symbol { row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        row.submenu = submenu
        return row
    }

    /// Runs 0.15s after the choice, so the menu is gone before screencapture shoots.
    @objc private func chosen(_ sender: NSMenuItem) {
        guard let run = sender.representedObject as? () -> Void else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: run)
    }

    /// NSMenuItemBadge on macOS 14+, a title suffix on 13.
    private static func setBadge(_ text: String, on row: NSMenuItem) {
        if #available(macOS 14, *) {
            row.badge = NSMenuItemBadge(string: text)
        } else {
            row.title += " (\(text))"
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    /// "Slack · Today, 09:03": the source app from the index, then when it was taken.
    private static func recentTitle(for url: URL) -> String {
        let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        let when = "\(dayFormatter.string(from: date)), \(timeFormatter.string(from: date))"
        guard let app = CaptureIndex.shared.entry(for: url)?.app else { return when }
        return "\(app) · \(when)"
    }

    /// A 48×30pt aspect-fill crop with 4pt corners.
    private static func menuThumbnail(_ source: NSImage?) -> NSImage? {
        guard let source, source.size.width > 0, source.size.height > 0 else { return nil }
        return NSImage(size: NSSize(width: 48, height: 30), flipped: false) { rect in
            let scale = max(rect.width / source.size.width, rect.height / source.size.height)
            let size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            source.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                   width: size.width, height: size.height))
            return true
        }
    }

    // MARK: - Recording indicator

    private func updateButton() {
        guard let button = statusItem.button else { return }
        if services.capture.isRecording {
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: nil)
            button.contentTintColor = Brand.nsRecording
            button.imagePosition = .imageLeft
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        } else {
            button.image = Self.barIcon
            button.contentTintColor = nil
            button.title = ""
            button.imagePosition = .imageOnly
            button.setAccessibilityValue(nil)
        }
    }

    /// The brand mark as a menu bar template image: crop-corner brackets + dot.
    static let barIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let frame = NSRect(x: 2, y: 2, width: 14, height: 14)
            let arm: CGFloat = 3.8
            NSColor.black.setStroke()
            let corners: [(CGPoint, CGPoint, CGPoint)] = [
                (CGPoint(x: frame.minX, y: frame.maxY - arm), CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.minX + arm, y: frame.maxY)),
                (CGPoint(x: frame.maxX - arm, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY - arm)),
                (CGPoint(x: frame.maxX, y: frame.minY + arm), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX - arm, y: frame.minY)),
                (CGPoint(x: frame.minX + arm, y: frame.minY), CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.minX, y: frame.minY + arm)),
            ]
            for (a, corner, b) in corners {
                let p = NSBezierPath()
                p.move(to: a)
                p.line(to: corner)
                p.line(to: b)
                p.lineWidth = 1.6
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                p.stroke()
            }
            NSColor.black.setFill()
            let r: CGFloat = 2.2
            NSBezierPath(ovalIn: NSRect(x: frame.midX - r, y: frame.midY - r, width: r * 2, height: r * 2)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SnapBar"
        return image
    }()

    private func recordingStateChanged() {
        updateButton()
        recordingTimer?.invalidate()
        recordingTimer = nil
        if services.capture.isRecording {
            // .common keeps it ticking while the menu is open.
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateElapsed() }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            recordingTimer = timer
            updateElapsed()
        }
    }

    private static let spokenDuration: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute, .second]
        return formatter
    }()

    private func updateElapsed() {
        guard let start = services.capture.recordingStartDate, let button = statusItem.button else { return }
        let elapsed = Int(Date().timeIntervalSince(start))
        let time = String(format: "%d:%02d", elapsed / 60, elapsed % 60)
        button.title = " " + time
        button.setAccessibilityValue("Recording, " + (Self.spokenDuration.string(from: TimeInterval(elapsed)) ?? time))
        if let stopItem {
            stopItem.title = "Stop Recording  \(time)"
            stopItem.attributedTitle = NSAttributedString(string: stopItem.title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular),
            ])
        }
    }
}

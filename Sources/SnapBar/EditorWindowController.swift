import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

// MARK: - Window controller

enum EditorWindowController {
    /// Open editors. NSWindow.delegate is weak, so this keeps each delegate (and its window) alive.
    private static var windows: [Delegate] = []

    /// Asks before closing over unsaved markup, keeps the title on the file Save writes to,
    /// and forgets the window once it closes. It also runs the toolbar and, as the window's
    /// delegate is in the responder chain, answers the File, Edit and View menu commands.
    private final class Delegate: NSObject, NSWindowDelegate, NSToolbarDelegate,
                                  NSSharingServicePickerToolbarItemDelegate, NSMenuItemValidation {
        let window: NSWindow
        let model: EditorModel
        // Unique per window: toolbars that share an identifier mirror each other's items.
        private let toolbar = NSToolbar(identifier: "SnapBarEditor.\(UUID().uuidString)")
        private var subscriptions: Set<AnyCancellable> = []
        private var keyMonitor: Any?

        // Toolbar controls; refresh() keeps them in step with the model.
        private let tools = NSSegmentedControl()
        private var moreTools: NSMenuToolbarItem?
        private var tintedTool: AnnoTool?
        private let colorWell = NSColorWell(style: .minimal)
        private let stroke = NSPopUpButton(frame: .zero, pullsDown: true)
        private let redact = HoverButton()
        private let beautify = NSButton()

        init(window: NSWindow, model: EditorModel) {
            self.window = window
            self.model = model
            super.init()
            window.delegate = self
            setUpControls()
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            window.toolbarStyle = .unified
            window.toolbar = toolbar
            model.undoManager = window.undoManager
            model.setPrivateItems(CaptureIndex.shared.privateItems(for: model.url))

            model.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.refresh() }
                .store(in: &subscriptions)
            // A capture opened straight into the editor may still be being checked.
            NotificationCenter.default.publisher(for: CaptureIndex.didFindPrivateInfo)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let self, (note.object as? URL)?.path == self.model.url.path,
                          let items = note.userInfo?["items"] as? [PrivateItem] else { return }
                    self.model.setPrivateItems(items.filter { Prefs.privateKinds.contains($0.kind) })
                }
                .store(in: &subscriptions)
            // A local monitor because SwiftUI's onKeyPress needs macOS 14.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, self.handleKey(event) else { return event }
                return nil
            }
            refresh()
        }

        // MARK: Window

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            model.commitPendingText()
            guard model.isDirty else { return true }
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(model.url.lastPathComponent)”?"
            alert.informativeText = "Your markup will be lost if you don't save it."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Don't Save")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: sender) { [self] response in
                switch response {
                case .alertFirstButtonReturn:
                    if save() { sender.close() } // a failed save keeps the window open
                case .alertSecondButtonReturn:
                    sender.close()
                default:
                    break
                }
            }
            return false
        }

        func windowWillClose(_ notification: Notification) {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            colorWell.deactivate()
            window.undoManager?.removeAllActions(withTarget: model)
            windows.removeAll { $0 === self }
        }

        /// Writes the markup. A failure stays on screen as a sheet and returns false.
        @discardableResult
        private func save(to destination: URL? = nil) -> Bool {
            do {
                try model.save(to: destination)
                return true
            } catch {
                let alert = NSAlert()
                alert.messageText = "SnapBar can't save “\((destination ?? model.url).lastPathComponent)”."
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window)
                return false
            }
        }

        // MARK: Keys

        /// One-key tools, Return for Done, ⌫ to delete, Esc to deselect. Typing in a text box keeps its keys.
        private func handleKey(_ event: NSEvent) -> Bool {
            let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            let typing = window.firstResponder is NSText
            switch Int(event.keyCode) {
            case kVK_Escape:
                if model.pendingTextAt != nil {
                    model.cancelPendingText()
                } else if plain, !typing {
                    model.select(nil)
                } else {
                    return false
                }
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                guard plain, !typing else { return false }
                done(nil)
                return true
            case kVK_Delete, kVK_ForwardDelete:
                guard plain, !typing, model.selected != nil else { return false }
                model.deleteSelection()
                return true
            default:
                guard plain, !typing, let key = event.charactersIgnoringModifiers?.lowercased(),
                      let tool = AnnoTool.allCases.first(where: { $0.key == key }) else { return false }
                choose(tool)
                return true
            }
        }

        private func choose(_ tool: AnnoTool) {
            if tool.isProFeature, !AppServices.shared.requirePro(.pixelate) {
                refresh() // puts the segmented control back on the current tool
                return
            }
            model.commitPendingText()
            model.tool = tool
        }

        // MARK: Toolbar

        private func setUpControls() {
            tools.segmentCount = AnnoTool.segmented.count
            tools.trackingMode = .selectOne
            tools.selectedSegmentBezelColor = .controlAccentColor
            for (i, tool) in AnnoTool.segmented.enumerated() {
                tools.setImage(Self.symbol(tool.symbol, tool.name), forSegment: i)
                tools.setWidth(28, forSegment: i)
                tools.setToolTip("\(tool.name) (\(tool.key.uppercased()))", forSegment: i)
            }
            tools.setAccessibilityLabel("Tools")
            tools.target = self
            tools.action = #selector(toolClicked(_:))

            colorWell.toolTip = "Color"
            colorWell.setAccessibilityLabel("Color")
            colorWell.target = self
            colorWell.action = #selector(colorChosen(_:))

            stroke.addItem(withTitle: "")
            stroke.lastItem?.image = Self.symbol("lineweight", "Stroke")
            for (title, width) in [("Thin", 2), ("Medium", 4), ("Thick", 8)] {
                stroke.addItem(withTitle: title)
                stroke.lastItem?.tag = width
            }
            stroke.bezelStyle = .toolbar
            stroke.imagePosition = .imageOnly
            stroke.toolTip = "Stroke"
            stroke.setAccessibilityLabel("Stroke")
            stroke.target = self
            stroke.action = #selector(strokeChosen(_:))

            redact.bezelStyle = .toolbar
            redact.image = Self.symbol("eye.slash", nil)
            redact.imagePosition = .imageLeading
            redact.toolTip = "Cover what looks private with solid bars"
            redact.onHover = { [weak self] in self?.model.previewingPrivate = $0 }
            redact.target = self
            redact.action = #selector(redactClicked(_:))

            beautify.setButtonType(.pushOnPushOff)
            beautify.bezelStyle = .toolbar
            beautify.image = Self.symbol("photo.artframe", "Beautify")
            beautify.imagePosition = .imageOnly
            beautify.toolTip = LicenseManager.shared.hasLicense ? "Beautify" : "Beautify (Pro)"
            beautify.target = self
            beautify.action = #selector(beautifyClicked(_:))
        }

        private static func symbol(_ name: String, _ label: String?) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: label)
        }

        private func moreToolsMenu() -> NSMenu {
            let menu = NSMenu()
            for (i, tool) in AnnoTool.more.enumerated() {
                let item = NSMenuItem(title: tool.isProFeature ? "\(tool.name) (Pro)" : tool.name,
                                      action: #selector(moreToolChosen(_:)), keyEquivalent: tool.key)
                item.keyEquivalentModifierMask = []
                item.image = Self.symbol(tool.symbol, nil)
                item.tag = i
                item.target = self
                if tool == .pixelate { item.toolTip = "For faces and pictures. Use Redact for text." }
                menu.addItem(item)
            }
            return menu
        }

        private func toolbarItem(_ id: NSToolbarItem.Identifier, _ label: String, _ view: NSView) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = label
            item.paletteLabel = label
            item.view = view
            return item
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [.tools, .moreTools, .color, .stroke, .flexibleSpace, .beautify, .share, .copy, .done]
        }

        /// Redact N comes and goes with the private info no bar covers yet.
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            toolbarDefaultItemIdentifiers(toolbar) + [.redact]
        }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            switch id {
            case .tools:
                return toolbarItem(id, "Tools", tools)
            case .moreTools:
                let more = NSMenuToolbarItem(itemIdentifier: id)
                more.menu = moreToolsMenu()
                more.image = Self.symbol("ellipsis.circle", "More Tools")
                more.label = "More Tools"
                more.toolTip = "More Tools"
                moreTools = more
                return more
            case .color:
                return toolbarItem(id, "Color", colorWell)
            case .stroke:
                return toolbarItem(id, "Stroke", stroke)
            case .redact:
                // Arrives after the window is sized, so it pushes Share and Beautify out rather than hide.
                let item = toolbarItem(id, "Redact", redact)
                item.visibilityPriority = .high
                return item
            case .beautify:
                let item = toolbarItem(id, "Beautify", beautify)
                item.visibilityPriority = .low
                return item
            case .share:
                let share = NSSharingServicePickerToolbarItem(itemIdentifier: id)
                share.delegate = self
                share.visibilityPriority = .low
                return share
            case .copy:
                let button = NSButton(title: "Copy", target: self, action: #selector(copy(_:)))
                button.bezelStyle = .toolbar
                button.toolTip = "Copy the image (⌘C)"
                return toolbarItem(id, "Copy", button)
            case .done:
                let doneItem = NSToolbarItem(itemIdentifier: id)
                doneItem.label = "Done"
                doneItem.toolTip = "Save and close (Return)"
                doneItem.visibilityPriority = .high
                if #available(macOS 26, *) {
                    // Toolbars on 26 ignore bezelColor; the prominent style is the system's tinted Done.
                    doneItem.title = "Done"
                    doneItem.isBordered = true
                    doneItem.target = self
                    doneItem.action = #selector(done(_:))
                    doneItem.style = .prominent
                } else {
                    let button = NSButton(title: "Done", target: self, action: #selector(done(_:)))
                    button.bezelColor = .controlAccentColor
                    doneItem.view = button
                }
                return doneItem
            default:
                return nil
            }
        }

        /// Puts the window and toolbar in step with the model.
        private func refresh() {
            let url = model.url
            if window.title != url.lastPathComponent { window.title = url.lastPathComponent }
            if window.representedURL != url { window.representedURL = url }
            window.isDocumentEdited = model.isDirty

            tools.selectedSegment = AnnoTool.segmented.firstIndex(of: model.tool) ?? -1
            if #available(macOS 26, *), tintedTool != model.tool {
                // Toolbars on 26 ignore selectedSegmentBezelColor, so the selected symbol carries the accent.
                tintedTool = model.tool
                let accent = NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor])
                for (i, tool) in AnnoTool.segmented.enumerated() {
                    let image = Self.symbol(tool.symbol, tool.name)
                    tools.setImage(tool == model.tool ? image?.withSymbolConfiguration(accent) : image, forSegment: i)
                }
            }
            let moreActive = AnnoTool.more.contains(model.tool)
            moreTools?.image = Self.symbol(moreActive ? model.tool.symbol : "ellipsis.circle", "More Tools")
            moreTools?.menu.items.forEach { $0.state = AnnoTool.more[$0.tag] == model.tool ? .on : .off }
            if colorWell.color != model.color { colorWell.color = model.color }
            stroke.itemArray.dropFirst().forEach { $0.state = CGFloat($0.tag) == model.lineWidth ? .on : .off }
            beautify.state = model.beautifyOn ? .on : .off

            let count = model.unresolvedPrivateRects.count
            redact.title = "Redact \(count)"
            let shown = toolbar.items.firstIndex { $0.itemIdentifier == .redact }
            if count > 0, shown == nil, let space = toolbar.items.firstIndex(where: { $0.itemIdentifier == .flexibleSpace }) {
                toolbar.insertItem(withItemIdentifier: .redact, at: space + 1)
            } else if count == 0, let shown {
                toolbar.removeItem(at: shown)
                if model.previewingPrivate { model.previewingPrivate = false }
            }
        }

        @objc private func toolClicked(_ sender: NSSegmentedControl) {
            guard AnnoTool.segmented.indices.contains(sender.selectedSegment) else { return }
            choose(AnnoTool.segmented[sender.selectedSegment])
        }

        @objc private func moreToolChosen(_ sender: NSMenuItem) {
            choose(AnnoTool.more[sender.tag])
        }

        @objc private func colorChosen(_ sender: NSColorWell) {
            model.setColor(sender.color)
        }

        @objc private func strokeChosen(_ sender: NSPopUpButton) {
            guard let width = sender.selectedItem?.tag, width > 0 else { return }
            model.setLineWidth(CGFloat(width))
        }

        @objc private func redactClicked(_ sender: Any?) {
            model.redactPrivateInfo()
        }

        @objc private func beautifyClicked(_ sender: NSButton) {
            // Turning it off never needs Pro, so a lapsed trial can't strand the backdrop on.
            if model.beautifyOn || AppServices.shared.requirePro(.beautify) {
                model.registerUndo("Beautify")
                model.beautifyOn.toggle()
            }
            refresh()
        }

        /// Saves in place if anything changed, copies when Settings says to, and closes without asking.
        @objc private func done(_ sender: Any?) {
            model.commitPendingText()
            if model.isDirty, !save() { return }
            if Prefs.copyToClipboard { model.copyToClipboard() }
            window.close()
        }

        /// AppKit also asks on every toolbar validation, so the image is rendered only once a service wants it.
        func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
            let provider = NSItemProvider()
            provider.registerObject(ofClass: NSImage.self, visibility: .all) { [weak self] completion in
                DispatchQueue.main.async {
                    self?.model.commitPendingText()
                    completion(self?.model.renderFinal(), nil)
                }
                return nil
            }
            return [provider]
        }

        // MARK: Main menu (File, Edit, View)

        @objc func saveDocument(_ sender: Any?) {
            save()
        }

        @objc func saveDocumentAs(_ sender: Any?) {
            let panel = NSSavePanel()
            let base = model.url.deletingPathExtension().lastPathComponent
            panel.nameFieldStringValue = "\(base) edited.png"
            panel.directoryURL = Prefs.saveDirURL
            panel.beginSheetModal(for: window) { [self] response in
                guard response == .OK, let dest = panel.url else { return }
                // Once the panel's sheet is gone, so a failure's alert can take its place.
                DispatchQueue.main.async { self.save(to: dest) }
            }
        }

        /// File › Share…: the toolbar's picker, opened from the top right of the canvas.
        @objc func share(_ sender: Any?) {
            guard let view = window.contentView else { return }
            let anchor = NSRect(x: view.bounds.maxX - 60, y: view.isFlipped ? 0 : view.bounds.maxY - 1, width: 1, height: 1)
            model.commitPendingText()
            NSSharingServicePicker(items: [model.renderFinal()])
                .show(relativeTo: anchor, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
        }

        /// ⌘C while no text box is being edited: the rendered image.
        @objc func copy(_ sender: Any?) {
            model.copyToClipboard()
            Toast.show("Copied")
        }

        @objc func delete(_ sender: Any?) {
            model.deleteSelection()
        }

        @objc func clearCrop(_ sender: Any?) {
            model.clearCrop()
        }

        @objc func zoomIn(_ sender: Any?) {
            model.zoom(1)
        }

        @objc func zoomOut(_ sender: Any?) {
            model.zoom(-1)
        }

        @objc func zoomToActualSize(_ sender: Any?) {
            model.zoomFactor = 1
        }

        @objc func zoomToFit(_ sender: Any?) {
            model.zoomFactor = nil
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem.action {
            case #selector(delete(_:)): return model.selected != nil
            case #selector(clearCrop(_:)): return model.cropRect != nil
            default: return true
            }
        }
    }

    /// Quit never calls windowShouldClose, so before terminating put each dirty editor's
    /// Save sheet up instead. Returns true if any editor still has unsaved markup.
    static func closeDirtyForQuit() -> Bool {
        let dirty = windows.filter { $0.model.commitPendingText(); return $0.model.isDirty }
        dirty.forEach { $0.window.performClose(nil) }
        return !dirty.isEmpty
    }

    static func open(_ url: URL) {
        // A second editor on the same file would save over the first one's markup.
        if let open = windows.first(where: { $0.model.url.standardizedFileURL == url.standardizedFileURL }) {
            NSApp.activate(ignoringOtherApps: true)
            open.window.makeKeyAndOrderFront(nil)
            return
        }
        guard let model = EditorModel(url: url) else {
            Toast.show("Can't edit this file", symbol: "exclamationmark.triangle", style: .warning)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: EditorView(model: model)))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        windows.append(Delegate(window: window, model: model))
        place(window, imageSize: model.imageSize)

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The image at 100% plus the canvas margin and the toolbar, within 85% of the screen
    /// under the pointer and at least 720×480, centered on that screen.
    private static func place(_ window: NSWindow, imageSize: CGSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let maxWidth = (visible.width * 0.85).rounded()
        window.setContentSize(NSSize(width: imageSize.width + 32, height: imageSize.height + 32))
        var frame = window.frame
        frame.size.width = max(720, min(frame.width, maxWidth))
        frame.size.height = max(480, min(frame.height, (visible.height * 0.85).rounded()))
        window.setFrame(frame, display: false)
        // The title takes a share of a unified toolbar, so at 720pt Color and Stroke would start
        // in the overflow menu: widen until every item shows, as far as the screen allows.
        window.layoutIfNeeded()
        while let toolbar = window.toolbar, let shown = toolbar.visibleItems?.count, shown < toolbar.items.count,
              frame.width + 20 <= maxWidth {
            frame.size.width += 20
            window.setFrame(frame, display: false)
            window.layoutIfNeeded()
        }
        frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
        window.setFrame(frame, display: false)
    }
}

/// Toolbar button that reports the pointer entering and leaving it (Redact N's preview).
private final class HoverButton: NSButton {
    var onHover: (Bool) -> Void = { _ in }
    private lazy var hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover(false)
    }
}

private extension NSToolbarItem.Identifier {
    static let tools = Self("tools")
    static let moreTools = Self("moreTools")
    static let color = Self("color")
    static let stroke = Self("stroke")
    static let redact = Self("redact")
    static let beautify = Self("beautify")
    static let share = Self("share")
    static let copy = Self("copy")
    static let done = Self("done")
}

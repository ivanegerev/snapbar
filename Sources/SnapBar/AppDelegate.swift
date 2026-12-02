import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = AppServices.shared
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.register()
        Prefs.migrate()
        installMainMenu()
        showInDockWhileWindowsAreOpen()
        statusController = StatusItemController(services: services)
        ShortcutStore.registerAll()
        _ = CaptureIndex.shared // reads captures from the first one on

        // Walk the user through Screen Recording permission up front instead
        // of letting the first capture fail silently.
        if !ScreenPermission.granted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                PermissionWindowController.shared.show()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                WelcomeWindowController.shared.showIfNeeded()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.services.runAutoCleanup()
            self?.services.checkForUpdatesIfDue()
            UpgradeWindowController.remindIfTrialEnding()
        }
        // A login-item app runs for weeks; the 0.9-day gate inside keeps this to one request a day.
        let updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.services.checkForUpdatesIfDue()
            UpgradeWindowController.remindIfTrialEnding()
        }
        updateTimer.tolerance = 600
    }

    /// Visible while a window puts SnapBar in the Dock. Either way AppKit only routes
    /// ⌘C/⌘V/⌘Z/⌘W/⌘Q to text fields and windows through the main menu's key equivalents.
    /// The editors implement the File and View actions; with no responder an item is disabled.
    private func installMainMenu() {
        let mainMenu = NSMenu()
        @discardableResult
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            for item in items { menu.addItem(item) }
            let host = NSMenuItem()
            host.submenu = menu
            mainMenu.addItem(host)
            return menu
        }
        func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            return item
        }
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        // ⌘+ needs ⇧ on most layouts; this hidden twin takes ⌘= too, as in Preview.
        let zoomInEquals = item("Zoom In", Selector(("zoomIn:")), "=")
        zoomInEquals.isHidden = true
        zoomInEquals.allowsKeyEquivalentWhenHidden = true
        submenu("SnapBar", [
            item("About SnapBar", #selector(showAbout), "", target: self),
            .separator(),
            item("Settings…", #selector(showSettings), ",", target: self),
            .separator(),
            item("Hide SnapBar", #selector(NSApplication.hide(_:)), "h"),
            hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit SnapBar", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("Save", #selector(NSDocument.save(_:)), "s"),
            item("Save As…", #selector(NSDocument.saveAs(_:)), "S"),
            item("Share…", Selector(("share:")), ""),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:)), ""),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Clear Crop", Selector(("clearCrop:")), ""),
        ])
        submenu("View", [
            item("Zoom In", Selector(("zoomIn:")), "+"),
            zoomInEquals,
            item("Zoom Out", Selector(("zoomOut:")), "-"),
            item("Actual Size", Selector(("zoomToActualSize:")), "0"),
            item("Zoom to Fit", Selector(("zoomToFit:")), "9"),
        ])
        NSApp.windowsMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
        ])
        NSApp.mainMenu = mainMenu
    }

    @objc private func showAbout() { services.showAbout() }
    @objc private func showSettings() { SettingsWindowController.shared.show() }

    /// Editors, Captures and Settings give SnapBar a Dock icon, ⌘Tab and its menus while
    /// any is open. Alerts, the About panel and the floating thumbnails are panels.
    private func showInDockWhileWindowsAreOpen() {
        func counts(_ window: NSWindow) -> Bool { window.styleMask.contains(.titled) && !(window is NSPanel) }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, counts(window), NSApp.activationPolicy() != .regular else { return }
            NSApp.setActivationPolicy(.regular)
            // Without this the menu bar can keep showing the previous app's menus.
            NSApp.activate(ignoringOtherApps: true)
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let closing = note.object as? NSWindow, counts(closing) else { return }
            let stillOpen = NSApp.windows.contains { $0 !== closing && counts($0) && ($0.isVisible || $0.isMiniaturized) }
            if !stillOpen { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// "Open With → SnapBar" from Finder: images land in the markup editor,
    /// movies in the clip trimmer.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true {
                ClipEditorWindowController.open(url)
            } else {
                EditorWindowController.open(url)
            }
        }
    }

    /// Unsaved markup cancels the quit and shows its Save sheet; quit again once it's handled.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        EditorWindowController.closeDirtyForQuit() ? .terminateCancel : .terminateNow
    }

    /// Every quit path (menu, ⌘Q, logout) lands here. The main queue never
    /// runs again after this returns, so the recording is finalized synchronously.
    func applicationWillTerminate(_ notification: Notification) {
        services.capture.stopRecordingAndWait()
    }
}

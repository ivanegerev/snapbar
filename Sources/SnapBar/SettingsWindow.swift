import SwiftUI
import AppKit
import ServiceManagement

/// Every tab is a grouped Form at one width; the window takes each tab's height.
private extension View {
    func settingsForm() -> some View {
        formStyle(.grouped).frame(width: 520).fixedSize()
    }
}

/// Secondary explanation under a toggle or row. Wraps instead of truncating.
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// An orange triangle and a short reason, under a row.
private struct Warning: View {
    let text: String
    var body: some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @AppStorage("playSound") private var playSound = true
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Toggle("Launch SnapBar at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { enabled in
                    do {
                        if enabled {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Toggle("Play capture sound", isOn: $playSound)
            Toggle("Check for updates daily", isOn: $autoCheckUpdates)
        }
        .settingsForm()
    }
}

// MARK: - Capture

struct CaptureSettingsView: View {
    @AppStorage("saveDir") private var saveDir = NSHomeDirectory() + "/Desktop"
    @AppStorage("format") private var format = "png"
    @AppStorage("screenshotPrefix") private var screenshotPrefix = "Screenshot"
    @AppStorage("recordingPrefix") private var recordingPrefix = "Screen Recording"
    @AppStorage("copyToClipboard") private var copyToClipboard = true
    @AppStorage("afterCapture") private var afterCapture = AfterCapture.thumbnail
    @AppStorage("windowShadow") private var windowShadow = true
    @AppStorage("showCursor") private var showCursor = true
    @AppStorage("delaySeconds") private var delaySeconds = 0
    @AppStorage("autoCleanupDays") private var autoCleanupDays = 0

    var body: some View {
        Form {
            Section {
                LabeledContent("Save to") {
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: folderPath))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: folderPath))
                        Button("Change…") { Prefs.chooseSaveFolder() }
                    }
                }
                Picker("Image format", selection: $format) {
                    Text("PNG").tag("png")
                    Text("JPEG").tag("jpg")
                    Text("HEIC").tag("heic")
                    Text("PDF").tag("pdf")
                    Text("TIFF").tag("tiff")
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Screenshot file name", text: $screenshotPrefix, prompt: Text("Screenshot"))
                    Note(previewFileName)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                TextField("Recording file name", text: $recordingPrefix, prompt: Text("Screen Recording"))
            }

            Section {
                Toggle("Copy screenshots to the clipboard", isOn: $copyToClipboard)
                Picker("After capture", selection: $afterCapture) {
                    Text("Show thumbnail").tag(AfterCapture.thumbnail)
                    Text("Open editor").tag(AfterCapture.editor)
                    Text("Do nothing").tag(AfterCapture.saveOnly)
                }
                .pickerStyle(.radioGroup)
                Toggle("Include window shadow", isOn: $windowShadow)
                Toggle("Show pointer in full-screen captures", isOn: $showCursor)
                Picker("Self-timer for every capture", selection: $delaySeconds) {
                    Text("Off").tag(0)
                    Text("3 seconds").tag(3)
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                }
            }

            Section {
                Picker("Move captures to the Trash", selection: $autoCleanupDays) {
                    Text("Never").tag(0)
                    Text("After 7 days").tag(7)
                    Text("After 30 days").tag(30)
                    Text("After 90 days").tag(90)
                }
                if autoCleanupDays > 0 {
                    Note("Captures SnapBar took more than \(autoCleanupDays) days ago move to the Trash at launch. Nothing else in the folder is touched.")
                }
            }
        }
        .settingsForm()
    }

    private var folderPath: String { (saveDir as NSString).expandingTildeInPath }

    /// Same rules as Prefs.screenshotPrefix and Prefs.newFileURL.
    private var previewFileName: String {
        let prefix = screenshotPrefix.trimmingCharacters(in: .whitespaces).isEmpty ? "Screenshot" : screenshotPrefix
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(fmt.string(from: Date())).\(format)"
    }
}

// MARK: - Recording

struct RecordingSettingsView: View {
    @AppStorage("recordMicrophone") private var recordMicrophone = false
    @AppStorage("showClicks") private var showClicks = false
    @ObservedObject private var services = AppServices.shared

    var body: some View {
        Form {
            Toggle("Record microphone audio", isOn: $recordMicrophone)
            Toggle("Highlight mouse clicks", isOn: $showClicks)
            Toggle("Hide desktop icons", isOn: Binding(
                get: { services.desktopIconsHidden },
                set: { if $0 != services.desktopIconsHidden { services.toggleDesktopIcons() } }
            ))
        }
        .settingsForm()
    }
}

// MARK: - Shortcuts

struct ShortcutsSettingsView: View {
    @State private var shortcuts: [Action: Shortcut] = [:]
    @State private var conflicts: [Action: ShortcutConflict] = [:]
    @State private var duplicates: [Action: Action] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(Action.allCases, id: \.self) { action in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(action.title)
                            Spacer()
                            ShortcutRecorder(title: action.title, shortcut: shortcuts[action]) { new in
                                record(new, for: action)
                            }
                        }
                        if let note = note(for: action) {
                            Warning(text: note)
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            duplicates = [:]
                            ShortcutStore.restoreDefaults()
                        }
                    }
                    Note("To use ⇧⌘3, ⇧⌘4 and ⇧⌘5, first turn off the Screenshots shortcuts in System Settings › Keyboard › Keyboard Shortcuts.")
                    Note("SnapBar can't always tell when another app uses a shortcut.")
                    Button("Open Keyboard Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                }
            }
        }
        .settingsForm()
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.didChange)) { _ in reload() }
    }

    private func note(for action: Action) -> String? {
        if let other = duplicates[action] { return "Already used for \(other.title)" }
        switch conflicts[action] {
        case .usedByAnotherApp: return "Used by another app"
        case .usedByMacOS: return "Used by macOS"
        case nil: return nil
        }
    }

    /// Refuses a combination another SnapBar action already has.
    private func record(_ new: Shortcut?, for action: Action) -> Bool {
        if let new, let other = Action.allCases.first(where: { $0 != action && shortcuts[$0] == new }) {
            duplicates[action] = other
            return false
        }
        duplicates[action] = nil
        ShortcutStore.set(new, for: action)
        return true
    }

    private func reload() {
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.compactMap { action in
            ShortcutStore.shortcut(for: action).map { (action, $0) }
        })
        conflicts = ShortcutStore.conflicts
    }
}

// MARK: - Privacy & Index

struct PrivacySettingsView: View {
    @AppStorage("indexCaptures") private var indexCaptures = true
    @AppStorage("detectPrivateInfo") private var detectPrivateInfo = true
    @AppStorage("autoRedactOnCopy") private var autoRedactOnCopy = false
    @State private var kinds = Prefs.privateKinds
    @State private var indexCount = 0
    @State private var indexBytes: Int64 = 0
    @State private var confirmStopIndexing = false
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { indexCaptures },
                    set: { on in if on { indexCaptures = true; CaptureIndex.shared.invalidate() } else { confirmStopIndexing = true } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Make captures searchable")
                        Note("SnapBar reads the text in each capture on this Mac and keeps it in a private index. Searching inside captures is part of SnapBar Pro.")
                    }
                }
            }

            Section {
                Toggle(isOn: $detectPrivateInfo) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Look for private info after each capture")
                        Note("Finds email addresses, API keys and card numbers so you can redact them. It can miss things, so look before you share.")
                    }
                }
                LabeledContent("Look for") {
                    VStack(alignment: .leading, spacing: 4) {
                        kindToggle("Email addresses", .email)
                        kindToggle("API keys and tokens", .key)
                        kindToggle("Card numbers", .card)
                        kindToggle("Phone numbers", .phone)
                    }
                }
                .disabled(!detectPrivateInfo)
                Toggle(isOn: Binding(
                    get: { autoRedactOnCopy && LicenseManager.shared.isPro },
                    set: { on in autoRedactOnCopy = on && AppServices.shared.requirePro(.autoRedact) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Redact automatically before copying (Pro)")
                        Note("The clipboard gets the image after the check, usually within a second.")
                    }
                }
                .disabled(!detectPrivateInfo)
            }

            Section {
                LabeledContent("Index") {
                    HStack(spacing: 8) {
                        Text(indexSummary)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Clear Index…") { confirmClear = true }
                            .disabled(indexCount == 0)
                    }
                }
            }
        }
        .settingsForm()
        .onAppear(perform: refreshIndex)
        .onReceive(NotificationCenter.default.publisher(for: CaptureIndex.didUpdate)) { _ in refreshIndex() }
        .alert("Stop making captures searchable?", isPresented: $confirmStopIndexing) {
            Button("Turn Off", role: .destructive) {
                indexCaptures = false
                CaptureIndex.shared.clear()
                refreshIndex()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("SnapBar deletes the text it stored for your captures. The captures themselves stay where they are.")
        }
        .alert("Clear the index?", isPresented: $confirmClear) {
            Button("Clear Index", role: .destructive) {
                CaptureIndex.shared.clear()
                refreshIndex()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("SnapBar deletes the text it read from your captures and reads them again the next time you open Captures.")
        }
    }

    private func kindToggle(_ title: String, _ kind: PrivateKind) -> some View {
        Toggle(title, isOn: Binding(
            get: { kinds.contains(kind) },
            set: { on in
                if on { kinds.insert(kind) } else { kinds.remove(kind) }
                Prefs.privateKinds = kinds
            }
        ))
        .toggleStyle(.checkbox)
    }

    private var indexSummary: String {
        let captures = indexCount == 1 ? "1 capture" : "\(indexCount) captures"
        let size = ByteCountFormatter()
        size.countStyle = .file
        size.allowsNonnumericFormatting = false
        return "\(captures) · \(size.string(fromByteCount: indexBytes))"
    }

    private func refreshIndex() {
        indexCount = CaptureIndex.shared.count
        indexBytes = CaptureIndex.shared.bytesOnDisk
    }
}

// MARK: - Pro

struct ProSettingsView: View {
    @ObservedObject private var license = LicenseManager.shared
    @State private var keyInput = ""
    @State private var activationFailed = false
    @State private var confirmDeactivate = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") { Text(status) }
            }
            if license.hasLicense {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("License key")
                        Text(license.licenseKey ?? "")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Legacy SNAP- keys can't be re-activated (activate() takes SNAP2- only), so deactivating would lose Pro.
                    if !LicenseManager.isLegacyKey(license.licenseKey ?? "") {
                        HStack {
                            Spacer()
                            Button("Deactivate on This Mac…") { confirmDeactivate = true }
                        }
                    }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("License key")
                        HStack(alignment: .top) {
                            TextField("License key", text: $keyInput, prompt: Text("SNAP2-…"), axis: .vertical)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(2...4)
                                .font(.system(.body, design: .monospaced))
                            Button("Activate", action: activate)
                                .disabled(keyInput.isEmpty)
                        }
                        if activationFailed {
                            Warning(text: "That key doesn't look right. Paste the whole key, starting with SNAP2-.")
                        }
                    }
                    HStack {
                        Spacer()
                        Button(LicenseManager.checkoutLive ? "Buy SnapBar Pro…" : "About SnapBar Pro…") {
                            UpgradeWindowController.shared.show()
                        }
                    }
                }
            }
        }
        .settingsForm()
        .onAppear(perform: fillKeyFromClipboard)
        .confirmationDialog("Deactivate SnapBar Pro on this Mac?", isPresented: $confirmDeactivate) {
            Button("Copy Key") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(license.licenseKey ?? "", forType: .string)
                Toast.show("License key copied", symbol: "doc.on.doc")
            }
            Button("Deactivate", role: .destructive) { license.deactivate() }
        } message: {
            Text("You'll need your key to activate again. Copy it first:\n\(license.licenseKey ?? "")")
        }
    }

    private var status: String {
        if license.hasLicense { return "Pro is active on this Mac" }
        if license.trialActive {
            let days = license.trialDaysLeft
            return "Pro trial: \(days) \(days == 1 ? "day" : "days") left"
        }
        return "Free"
    }

    private func activate() {
        activationFailed = !license.activate(keyInput)
        if !activationFailed {
            keyInput = ""
        }
    }

    /// Only a key that passes the signature check is pasted in, never other clipboard text.
    private func fillKeyFromClipboard() {
        guard keyInput.isEmpty, !license.hasLicense,
              let text = NSPasteboard.general.string(forType: .string) else { return }
        let key = LicenseManager.normalize(text)
        if LicenseManager.isValidKey(key) { keyInput = key }
    }
}

// MARK: - Window

enum SettingsTab: CaseIterable {
    case general, capture, recording, shortcuts, privacy, pro

    var title: String {
        switch self {
        case .general: return "General"
        case .capture: return "Capture"
        case .recording: return "Recording"
        case .shortcuts: return "Shortcuts"
        case .privacy: return "Privacy & Index"
        case .pro: return "Pro"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .capture: return "camera.viewfinder"
        case .recording: return "record.circle"
        case .shortcuts: return "keyboard"
        case .privacy: return "hand.raised"
        case .pro: return "checkmark.seal"
        }
    }

    fileprivate var view: AnyView {
        switch self {
        case .general: return AnyView(GeneralSettingsView())
        case .capture: return AnyView(CaptureSettingsView())
        case .recording: return AnyView(RecordingSettingsView())
        case .shortcuts: return AnyView(ShortcutsSettingsView())
        case .privacy: return AnyView(PrivacySettingsView())
        case .pro: return AnyView(ProSettingsView())
        }
    }
}

/// Owns the single settings window: a toolbar of tabs that resizes to each tab and takes its title.
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let tabs = NSTabViewController()

    func show(tab: SettingsTab? = nil) {
        if window == nil {
            tabs.tabStyle = .toolbar
            for tab in SettingsTab.allCases {
                let hosting = NSHostingController(rootView: tab.view)
                hosting.sizingOptions = .preferredContentSize
                hosting.title = tab.title
                let item = NSTabViewItem(viewController: hosting)
                item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
                tabs.addTabViewItem(item)
            }
            let win = NSWindow(contentViewController: tabs)
            win.styleMask = [.titled, .closable]
            win.toolbarStyle = .preference
            win.isReleasedWhenClosed = false
            win.center()
            window = win
        }
        if let tab, let index = SettingsTab.allCases.firstIndex(of: tab) {
            tabs.selectedTabViewItemIndex = index
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

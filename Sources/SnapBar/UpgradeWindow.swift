import SwiftUI
import AppKit

/// The "SnapBar Pro" window: what Pro adds, the one price, and license key entry.
struct UpgradeView: View {
    let feature: ProFeature?
    @ObservedObject private var license = LicenseManager.shared
    @State private var keyInput = ""
    @State private var showKeyEntry = false
    @State private var activationFailed = false
    @State private var confirmDeactivate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("SnapBar Pro").font(.title2.weight(.semibold))
                    Text(status)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let usage {
                        Text(usage)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(ProFeature.allCases, id: \.self) { f in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: f.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(line(f)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if license.hasLicense {
                activatedBox
            } else {
                purchase
                activationRow
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .onAppear(perform: fillKeyFromClipboard)
    }

    private var status: String {
        if license.hasLicense { return "Pro is active on this Mac." }
        let trial = license.trialActive
            ? "Your trial has \(license.trialDaysLeft) \(license.trialDaysLeft == 1 ? "day" : "days") left."
            : "Your trial has ended."
        return feature.map { "\($0.title) is part of SnapBar Pro. " + trial } ?? trial
    }

    /// Local counts only, shown once there is something to count.
    private var usage: String? {
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? "\(n) \(n == 1 ? one : many)" : nil }
        let parts = [
            count(Prefs.indexCaptures ? CaptureIndex.shared.count : 0, "capture searchable", "captures searchable"),
            count(Usage.count(.pin), "pin", "pins"),
            count(Usage.count(.gif), "GIF", "GIFs"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : "So far: " + parts.joined(separator: ", ") + "."
    }

    private func line(_ feature: ProFeature) -> String {
        switch feature {
        case .search: return "Search every capture by the words in it"
        case .pin: return "Pin screenshots above other windows"
        case .beautify: return "Beautify: backdrop, padding, rounded corners"
        case .pixelate: return "Pixelate faces and pictures"
        case .gif: return "Export clips as GIFs"
        case .autoRedact: return "Redact private info automatically when you copy"
        }
    }

    private var purchase: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("$19.99, once. Includes every 2.x update. Your key works offline, with no account.")
                .fixedSize(horizontal: false, vertical: true)
            if LicenseManager.checkoutLive {
                Button("Buy SnapBar Pro") { NSWorkspace.shared.open(LicenseManager.checkoutURL) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Text("Checkout opens soon. Email me for a key: [ivanegerev@icloud.com](mailto:ivanegerev@icloud.com)")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var activationRow: some View {
        DisclosureGroup("Enter License Key…", isExpanded: $showKeyEntry) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    TextField("SNAP2-…", text: $keyInput, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                    Button("Activate") {
                        activationFailed = !license.activate(keyInput)
                    }
                    .disabled(keyInput.isEmpty)
                }
                if activationFailed {
                    Label {
                        Text("That key doesn't look right. Paste the whole key, starting with SNAP2-.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        }
    }

    private var activatedBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(license.licenseKey ?? "")
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            // Legacy SNAP- keys can't be re-activated (activate() takes SNAP2- only), so deactivating would lose Pro.
            if !LicenseManager.isLegacyKey(license.licenseKey ?? "") {
                Button("Deactivate on This Mac…") { confirmDeactivate = true }
                    .buttonStyle(.link)
            }
        }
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

    private func fillKeyFromClipboard() {
        // The length cap keeps a huge clipboard from stalling the window on open.
        guard !license.hasLicense, keyInput.isEmpty,
              let text = NSPasteboard.general.string(forType: .string), text.utf16.count < 4096 else { return }
        let key = LicenseManager.normalize(text)
        guard LicenseManager.isValidKey(key) else { return }
        keyInput = key
        showKeyEntry = true
    }
}

final class UpgradeWindowController {
    static let shared = UpgradeWindowController()
    private var window: NSWindow?

    func show(feature: ProFeature? = nil) {
        if let window, window.isVisible, let hosting = window.contentViewController as? NSHostingController<UpgradeView> {
            hosting.rootView = UpgradeView(feature: feature)
        } else {
            // A fresh window each time, so the clipboard check runs on every open.
            let win = NSWindow(contentViewController: NSHostingController(rootView: UpgradeView(feature: feature)))
            win.title = "SnapBar Pro"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.center()
            window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private static let trialNoticeKey = "trialEndingNoticeShown"

    /// The one trial reminder, on day 5. After that the only prompt is this window, on a locked feature.
    static func remindIfTrialEnding() {
        let license = LicenseManager.shared
        guard !license.hasLicense, license.trialStarted, license.trialDaysLeft == 2,
              !UserDefaults.standard.bool(forKey: trialNoticeKey) else { return }
        UserDefaults.standard.set(true, forKey: trialNoticeKey)
        Toast.show("Your Pro trial ends in 2 days.", symbol: "clock",
                   action: Toast.Action(title: "Buy…") { shared.show() })
    }
}

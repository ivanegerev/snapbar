import SwiftUI
import AppKit

/// Reopens the first-run window at the saved step after launch.
final class WelcomeWindowController {
    static let shared = WelcomeWindowController()

    func showIfNeeded() {
        _ = OnboardingWindowController.shared // finishes onboarding on the first capture, window or not
        // A 1.x install that has the grant again needs no new-signature line later.
        if Prefs.hasOnboarded && Prefs.onboardingStep == 0 { Prefs.onboardingStep = 4 }
        // Step 3 is saved right before Quit & Reopen; 1.x users already have hasOnboarded.
        guard ScreenPermission.granted, !Prefs.hasOnboarded || Prefs.onboardingStep == 3 else { return }
        OnboardingWindowController.shared.show()
    }
}

/// The one first-run window: Screen Recording, reopen, first capture.
/// It closes itself on the first capture and the thumbnail takes over.
final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?
    /// A grant seen while running still needs a reopen before captures work.
    private var sawDenied = false

    private init() {
        // Lives for the app's lifetime: a first capture taken after closing the window still counts.
        NotificationCenter.default.addObserver(
            forName: AppServices.capturesChanged, object: nil, queue: .main
        ) { [weak self] note in
            guard note.userInfo?["isNewCapture"] as? Bool == true,
                  !Prefs.hasOnboarded || Prefs.onboardingStep != 4 else { return }
            self?.finish()
        }
    }

    func show() {
        if !ScreenPermission.granted { sawDenied = true }
        if window == nil {
            let hosting = NSHostingController(rootView: OnboardingView(reopenNeeded: sawDenied))
            let win = NSWindow(contentViewController: hosting)
            win.title = "Welcome to SnapBar"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.center()
            window = win
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: win, queue: .main
            ) { [weak self] _ in
                // Drop the window once AppKit is done closing it, so the view's
                // 1 Hz timer goes with it instead of polling for the app's lifetime.
                DispatchQueue.main.async {
                    guard let self, self.window?.isVisible == false else { return }
                    if let o = self.closeObserver { NotificationCenter.default.removeObserver(o) }
                    self.closeObserver = nil
                    self.window = nil
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func finish() {
        Prefs.hasOnboarded = true
        Prefs.onboardingStep = 4
        window?.close()
    }
}

private struct OnboardingView: View {
    let reopenNeeded: Bool
    @State private var granted = ScreenPermission.granted
    /// 1.x installs lose the grant because 2.0 is the first Developer ID build.
    private let newSignature = Prefs.hasOnboarded && Prefs.onboardingStep == 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var step: Int { !granted ? 1 : reopenNeeded ? 2 : 3 }

    private var screenshotDetail: String {
        let start = ShortcutStore.shortcut(for: .captureArea).map { "Press \($0.displayString) and drag over anything." }
            ?? "Click Take a Screenshot and drag over anything."
        return start + " It's copied, ready to paste. You can change shortcuts in Settings."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("SnapBar takes screenshots and screen recordings from your menu bar.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text("It lives here:")
                        Image(nsImage: StatusItemController.barIcon)
                            .renderingMode(.template)
                            .resizable()
                            .frame(width: 18, height: 18)
                            .accessibilityLabel("SnapBar menu bar icon")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                row(1, "Allow Screen Recording",
                    (newSignature && !granted ? "SnapBar 2 has a new signature, so macOS asks for Screen Recording again.\n" : "")
                        + "macOS asks once. SnapBar uses the same capture engine as ⇧⌘5.") {
                    Button("Open System Settings") {
                        ScreenPermission.request()
                        // The system prompt only appears once; the
                        // reliable path is System Settings.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            if !ScreenPermission.granted { ScreenPermission.openSystemSettings() }
                        }
                    }
                }
                row(2, "Quit & Reopen SnapBar", "macOS applies the permission after SnapBar reopens.") {
                    Button("Quit & Reopen") {
                        Prefs.onboardingStep = 3
                        ScreenPermission.relaunch()
                    }
                }
                row(3, "Take a screenshot", screenshotDetail) {
                    Button("Take a Screenshot") { Action.captureArea.run() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520, alignment: .leading)
        .onReceive(timer) { _ in granted = ScreenPermission.granted }
    }

    private func row<B: View>(_ n: Int, _ title: String, _ detail: String, @ViewBuilder button: () -> B) -> some View {
        let done = n < step
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color(nsColor: .systemGreen) : Color(nsColor: .tertiaryLabelColor))
                .accessibilityLabel(done ? "Done" : "Not done")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            button().disabled(n != step)
        }
    }
}

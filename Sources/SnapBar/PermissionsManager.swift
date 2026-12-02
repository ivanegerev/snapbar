import AppKit
import CoreGraphics

/// Screen Recording (TCC) permission handling.
///
/// macOS quirks this deals with:
/// - The grant only takes effect after the app relaunches — captures fail
///   silently until then.
/// - Ad-hoc signed builds lose the grant whenever the binary changes, so the
///   system re-prompts after updates.
enum ScreenPermission {
    static var granted: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt (only works once per TCC state — afterwards the
    /// user must flip the toggle in System Settings).
    static func request() {
        CGRequestScreenCaptureAccess()
    }

    static func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    /// Relaunches the app so a fresh grant takes effect.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Path goes in as $0, never into the script, so $ ` " in it stay literal.
        proc.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? proc.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Window

/// Opens the first-run window, which shows step 1 while access is missing.
final class PermissionWindowController {
    static let shared = PermissionWindowController()

    func show() {
        OnboardingWindowController.shared.show()
    }
}

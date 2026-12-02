import AppKit

/// What happens after a capture is saved. Recordings follow the same choice.
enum AfterCapture: String { case thumbnail, editor, saveOnly }

/// UserDefaults-backed preferences. Keys match the @AppStorage keys in SettingsView.
enum Prefs {
    static let defaults: [String: Any] = [
        "saveDir": NSHomeDirectory() + "/Pictures/SnapBar",
        "format": "png",
        "copyToClipboard": true,
        "playSound": true,
        "windowShadow": true,
        "showCursor": true,
        "delaySeconds": 0,
        "recordMicrophone": false,
        "showClicks": false,
        "recentCaptures": [String](),
        "screenshotPrefix": "Screenshot",
        "recordingPrefix": "Screen Recording",
        "autoCleanupDays": 0,
        "autoCheckUpdates": true,
        "hasOnboarded": false,
        "afterCapture": AfterCapture.thumbnail.rawValue,
        "indexCaptures": true,
        "detectPrivateInfo": true,
        "privateKinds": [PrivateKind.email, .key, .card].map(\.rawValue),
        "autoRedactOnCopy": false,
        "onboardingStep": 0,
    ]

    static func register() {
        UserDefaults.standard.register(defaults: defaults)
    }

    /// One-time moves from 1.x settings on the first 2.0 launch.
    static func migrate() {
        let ud = UserDefaults.standard
        guard ud.integer(forKey: "prefsVersion") < 2 else { return }
        // Explicit values only: registered defaults would read 1.x's editor-first default as a choice.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        for (key, value) in migrated(from: ud.persistentDomain(forName: domain) ?? [:]) {
            ud.set(value, forKey: key)
        }
        ud.set(2, forKey: "prefsVersion")
    }

    /// The values a 1.x install keeps, from what it explicitly stored.
    static func migrated(from old: [String: Any]) -> [String: Any] {
        var new: [String: Any] = [:]
        // 1.x stamped firstLaunchDate on launch and saved to the Desktop by default;
        // only new installs move to ~/Pictures/SnapBar.
        if old["firstLaunchDate"] != nil && old["saveDir"] == nil {
            new["saveDir"] = NSHomeDirectory() + "/Desktop"
        }
        if old["openEditorAfterCapture"] as? Bool == true {
            new["afterCapture"] = AfterCapture.editor.rawValue
        } else if old["showThumbnail"] as? Bool == false {
            new["afterCapture"] = AfterCapture.saveOnly.rawValue
        }
        return new
    }

    static var saveDir: String { UserDefaults.standard.string(forKey: "saveDir") ?? NSHomeDirectory() + "/Pictures/SnapBar" }
    static var format: String { UserDefaults.standard.string(forKey: "format") ?? "png" }
    static var copyToClipboard: Bool { UserDefaults.standard.bool(forKey: "copyToClipboard") }
    static var playSound: Bool { UserDefaults.standard.bool(forKey: "playSound") }
    static var windowShadow: Bool { UserDefaults.standard.bool(forKey: "windowShadow") }
    static var showCursor: Bool { UserDefaults.standard.bool(forKey: "showCursor") }
    static var delaySeconds: Int { UserDefaults.standard.integer(forKey: "delaySeconds") }
    static var recordMicrophone: Bool { UserDefaults.standard.bool(forKey: "recordMicrophone") }
    static var showClicks: Bool { UserDefaults.standard.bool(forKey: "showClicks") }
    static var screenshotPrefix: String {
        let raw = UserDefaults.standard.string(forKey: "screenshotPrefix") ?? "Screenshot"
        return raw.trimmingCharacters(in: .whitespaces).isEmpty ? "Screenshot" : raw
    }
    static var recordingPrefix: String {
        let raw = UserDefaults.standard.string(forKey: "recordingPrefix") ?? "Screen Recording"
        return raw.trimmingCharacters(in: .whitespaces).isEmpty ? "Screen Recording" : raw
    }
    static var autoCleanupDays: Int { UserDefaults.standard.integer(forKey: "autoCleanupDays") }
    static var autoCheckUpdates: Bool { UserDefaults.standard.bool(forKey: "autoCheckUpdates") }
    static var hasOnboarded: Bool {
        get { UserDefaults.standard.bool(forKey: "hasOnboarded") }
        set { UserDefaults.standard.set(newValue, forKey: "hasOnboarded") }
    }

    static var afterCapture: AfterCapture {
        get { AfterCapture(rawValue: UserDefaults.standard.string(forKey: "afterCapture") ?? "") ?? .thumbnail }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "afterCapture") }
    }
    static var indexCaptures: Bool {
        get { UserDefaults.standard.bool(forKey: "indexCaptures") }
        set { UserDefaults.standard.set(newValue, forKey: "indexCaptures") }
    }
    static var detectPrivateInfo: Bool {
        get { UserDefaults.standard.bool(forKey: "detectPrivateInfo") }
        set { UserDefaults.standard.set(newValue, forKey: "detectPrivateInfo") }
    }
    static var privateKinds: Set<PrivateKind> {
        get { Set((UserDefaults.standard.stringArray(forKey: "privateKinds") ?? []).compactMap(PrivateKind.init(rawValue:))) }
        set { UserDefaults.standard.set(PrivateKind.allCases.filter(newValue.contains).map(\.rawValue), forKey: "privateKinds") }
    }
    static var autoRedactOnCopy: Bool {
        get { UserDefaults.standard.bool(forKey: "autoRedactOnCopy") }
        set { UserDefaults.standard.set(newValue, forKey: "autoRedactOnCopy") }
    }
    /// 0 none, 1 permission, 2 reopen, 3 first capture, 4 done.
    static var onboardingStep: Int {
        get { UserDefaults.standard.integer(forKey: "onboardingStep") }
        set { UserDefaults.standard.set(newValue, forKey: "onboardingStep") }
    }

    /// Asks for a new save folder. Returns false when the user cancels.
    @discardableResult
    static func chooseSaveFolder() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where SnapBar saves captures."
        panel.directoryURL = saveDirURL
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        UserDefaults.standard.set(url.path, forKey: "saveDir")
        return true
    }

    static var saveDirURL: URL {
        let url = URL(fileURLWithPath: (saveDir as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Builds a unique "Screenshot 2026-07-03 at 10.15.30.png"-style URL in the save folder.
    static func newFileURL(prefix: String, ext: String) -> URL {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = fmt.string(from: Date())
        let dir = saveDirURL
        var url = dir.appendingPathComponent("\(prefix) \(stamp).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(prefix) \(stamp) (\(counter)).\(ext)")
            counter += 1
        }
        return url
    }

    /// Scratch file for an export that will replace `dest` via `replaceItemAt` (which keeps
    /// the destination's xattrs and Finder tags). Lives in the volume's TemporaryItems, so a
    /// crash mid-export never leaves a hidden partial file in the user's folder.
    static func replacementTempURL(for dest: URL) -> URL {
        let dir = (try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dest, create: true
        )) ?? dest.deletingLastPathComponent()
        return dir.appendingPathComponent(".\(UUID().uuidString).\(dest.pathExtension)")
    }
}

/// Rolling list of recent capture file paths, persisted in UserDefaults.
enum Recents {
    private static let key = "recentCaptures"
    private static let capacity = 12

    static func add(_ url: URL) {
        var paths = list().map(\.path)
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        if paths.count > capacity { paths = Array(paths.prefix(capacity)) }
        UserDefaults.standard.set(paths, forKey: key)
    }

    static func list() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func remove(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == url.path }
        UserDefaults.standard.set(paths, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.set([String](), forKey: key)
    }
}

/// Marks files SnapBar captured itself with an extended attribute, so
/// housekeeping can tell them apart from look-alikes. macOS names its own
/// screenshots exactly like ours ("Screenshot 2026-10-05 at 23.10.11.png")
/// and saves them to the same Desktop, so a file name proves nothing.
enum CaptureTag {
    private static let attrName = "com.ivanegerev.snapbar.capture"

    static func mark(_ url: URL) {
        let value: [UInt8] = [0x31]
        url.withUnsafeFileSystemRepresentation { (path: UnsafePointer<CChar>?) -> Void in
            guard let path else { return }
            _ = value.withUnsafeBytes { buf -> Int32 in
                setxattr(path, attrName, buf.baseAddress, buf.count, 0, 0)
            }
        }
    }

    static func unmark(_ url: URL) {
        url.withUnsafeFileSystemRepresentation { (path: UnsafePointer<CChar>?) -> Void in
            guard let path else { return }
            _ = removexattr(path, attrName, 0)
        }
    }

    static func isMarked(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { (path: UnsafePointer<CChar>?) -> Bool in
            guard let path else { return false }
            return getxattr(path, attrName, nil, 0, 0, 0) >= 0
        }
    }
}

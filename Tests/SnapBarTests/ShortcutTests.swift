import AppKit
import Carbon.HIToolbox
import XCTest
@testable import SnapBar

final class ShortcutTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // Keeps the test process off the real global hotkeys.
        ShortcutStore.suspend()
    }

    override func tearDown() {
        ShortcutStore.restoreDefaults()
        super.tearDown()
    }

    private func keyDown(_ keyCode: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                         keyCode: UInt16(keyCode))!
    }

    func testModifiersDisplayInMacOSOrder() {
        let all = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        XCTAssertEqual(Shortcut(keyCode: UInt32(kVK_F5), carbonModifiers: all).displayString, "⌃⌥⇧⌘F5")
        XCTAssertEqual(Shortcut(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey)).displayString, "⌃Space")
    }

    /// The key itself depends on the keyboard layout, so check the menu and the label agree.
    func testDefaultsShowControlShiftAndMatchTheMenu() throws {
        for action in Action.allCases {
            let shortcut = try XCTUnwrap(action.defaultShortcut)
            let prefix = action == .recordScreen ? "⌃⌥⇧" : "⌃⇧"
            XCTAssertEqual(shortcut.displayString, prefix + shortcut.menuKeyEquivalent.uppercased(), "\(action)")
            XCTAssertEqual(shortcut.menuKeyEquivalent, shortcut.menuKeyEquivalent.lowercased())
            XCTAssertEqual(shortcut.menuModifierMask, action == .recordScreen ? [.control, .option, .shift] : [.control, .shift])
        }
    }

    func testFunctionKeyUsesTheMenuFunctionKeyCharacter() {
        let f5 = Shortcut(keyCode: UInt32(kVK_F5), carbonModifiers: 0)
        XCTAssertEqual(f5.menuKeyEquivalent, String(Character(Unicode.Scalar(UInt32(NSF5FunctionKey))!)))
    }

    func testEventNeedsControlOrCommandUnlessFunctionKey() {
        let ctrlShift4 = Shortcut(event: keyDown(kVK_ANSI_4, [.control, .shift]))
        XCTAssertEqual(ctrlShift4, Shortcut(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: UInt32(controlKey | shiftKey)))
        XCTAssertNil(Shortcut(event: keyDown(kVK_ANSI_4, [.shift])))
        // macOS 15 refuses ⌥ and ⌥⇧ alone.
        XCTAssertNil(Shortcut(event: keyDown(kVK_ANSI_A, [.option])))
        XCTAssertNil(Shortcut(event: keyDown(kVK_ANSI_A, [.option, .shift])))
        XCTAssertNotNil(Shortcut(event: keyDown(kVK_ANSI_A, [.option, .command])))
        XCTAssertNil(Shortcut(event: keyDown(kVK_ANSI_4, [])))
        XCTAssertNotNil(Shortcut(event: keyDown(kVK_F5, [])))
        XCTAssertEqual(Shortcut(event: keyDown(kVK_F5, [.shift]))?.carbonModifiers, UInt32(shiftKey))
        // Caps Lock and the function-key flag aren't part of a shortcut.
        XCTAssertEqual(Shortcut(event: keyDown(kVK_ANSI_4, [.control, .capsLock, .function])),
                       Shortcut(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: UInt32(controlKey)))
    }

    func testStoreKeepsChoicesNoneAndDefaults() {
        let custom = Shortcut(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | optionKey))
        ShortcutStore.set(custom, for: .pickColor)
        XCTAssertEqual(ShortcutStore.shortcut(for: .pickColor), custom)
        ShortcutStore.set(nil, for: .pickColor)
        XCTAssertNil(ShortcutStore.shortcut(for: .pickColor))
        ShortcutStore.restoreDefaults()
        XCTAssertEqual(ShortcutStore.shortcut(for: .pickColor), Action.pickColor.defaultShortcut)
    }

    /// Assumes the macOS screenshot shortcuts are on, as they are by default.
    func testSystemScreenshotShortcutIsAConflict() {
        ShortcutStore.set(Shortcut(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: UInt32(cmdKey | shiftKey)), for: .captureArea)
        XCTAssertEqual(ShortcutStore.conflicts[.captureArea], .usedByMacOS)
    }
}

final class PrefsMigrationTests: XCTestCase {
    private let desktop = NSHomeDirectory() + "/Desktop"

    func testOneXInstallKeepsTheDesktop() {
        XCTAssertEqual(Prefs.migrated(from: ["firstLaunchDate": Date()])["saveDir"] as? String, desktop)
        XCTAssertNil(Prefs.migrated(from: ["firstLaunchDate": Date(), "saveDir": "/tmp/x"])["saveDir"])
    }

    func testNewInstallGetsTheNewDefaults() {
        XCTAssertTrue(Prefs.migrated(from: [:]).isEmpty)
    }

    func testExplicitAfterCaptureChoicesCarryOver() {
        XCTAssertEqual(Prefs.migrated(from: ["openEditorAfterCapture": true])["afterCapture"] as? String, "editor")
        XCTAssertEqual(Prefs.migrated(from: ["showThumbnail": false])["afterCapture"] as? String, "saveOnly")
        XCTAssertEqual(Prefs.migrated(from: ["openEditorAfterCapture": true, "showThumbnail": false])["afterCapture"] as? String, "editor")
        XCTAssertNil(Prefs.migrated(from: ["openEditorAfterCapture": false, "showThumbnail": true])["afterCapture"])
    }
}

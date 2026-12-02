import XCTest
@testable import SnapBar

final class ActionTests: XCTestCase {
    func testDefaultShortcutsAreUnique() {
        let shortcuts = Action.allCases.compactMap(\.defaultShortcut)
        XCTAssertEqual(shortcuts.count, Action.allCases.count)
        XCTAssertEqual(Set(shortcuts).count, shortcuts.count)
    }
}

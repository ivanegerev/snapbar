import XCTest
import SwiftUI
@testable import SnapBar

final class ChiselTests: XCTestCase {
    private let box = CGRect(x: 10, y: 20, width: 100, height: 20)

    func testFoundSwipeCutsTheTopLeftByHalfTheHeight() {
        let path = Chisel(slant: 1).path(in: box)
        XCTAssertEqual(path.boundingRect, box)
        XCTAssertFalse(path.contains(CGPoint(x: box.minX + 1, y: box.minY + 1)))
        XCTAssertTrue(path.contains(CGPoint(x: box.minX + 1, y: box.maxY - 1)))
        XCTAssertTrue(path.contains(CGPoint(x: box.minX + 11, y: box.minY + 1)))
    }

    func testBarIsTheWholeBox() {
        let path = Chisel(slant: 0).path(in: box)
        XCTAssertTrue(path.contains(CGPoint(x: box.minX + 0.5, y: box.minY + 0.5)))
        XCTAssertEqual(path.boundingRect, box)
    }
}

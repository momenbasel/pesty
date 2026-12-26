import XCTest
@testable import Pesty

@MainActor
final class QuickPreviewTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1512, height: 944)

    func testSitsAboveTheBarAndInsideTheScreen() {
        let bar = NSRect(x: 0, y: 0, width: 1512, height: 330)
        let frame = QuickPreviewController.frame(above: bar, in: screen)
        XCTAssertGreaterThan(frame.minY, bar.maxY)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertEqual(frame.midX, screen.midX)
    }

    func testStaysReadableOverATallBar() {
        let bar = NSRect(x: 0, y: 0, width: 1512, height: 860)
        let frame = QuickPreviewController.frame(above: bar, in: screen)
        XCTAssertEqual(frame.height, QuickPreviewController.minimumHeight)
        XCTAssertTrue(screen.contains(frame))
    }

    func testFollowsAScreenWithAnOffsetOrigin() {
        let left = NSRect(x: -1280, y: 200, width: 1280, height: 700)
        let bar = NSRect(x: -1280, y: 200, width: 1280, height: 330)
        XCTAssertTrue(left.contains(QuickPreviewController.frame(above: bar, in: left)))
    }
}

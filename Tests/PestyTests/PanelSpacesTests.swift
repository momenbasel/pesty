import AppKit
import XCTest
@testable import Pesty

@MainActor
final class PanelSpacesTests: XCTestCase {
    private final class RecordingPanel: NSPanel {
        var pretendVisible = false
        var recorded: [NSWindow.CollectionBehavior] = []

        override var isVisible: Bool { pretendVisible }
        override var collectionBehavior: NSWindow.CollectionBehavior {
            get { super.collectionBehavior }
            set { recorded.append(newValue); super.collectionBehavior = newValue }
        }
    }

    private let everywhere: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

    private func makePanel(_ behavior: NSWindow.CollectionBehavior) -> RecordingPanel {
        let panel = RecordingPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = behavior
        panel.recorded = []
        return panel
    }

    func testHiddenPanelIsClearedAndRestored() {
        let panel = makePanel(everywhere)
        panel.rejoinAllSpaces()
        XCTAssertEqual(panel.recorded, [[], everywhere])
        XCTAssertEqual(panel.collectionBehavior, everywhere)
    }

    func testVisiblePanelIsLeftAlone() {
        let panel = makePanel(everywhere)
        panel.pretendVisible = true
        panel.rejoinAllSpaces()
        XCTAssertEqual(panel.recorded, [])
    }

    func testWindowOfOneSpaceIsLeftAlone() {
        let panel = makePanel([.fullScreenPrimary])
        panel.rejoinAllSpaces()
        XCTAssertEqual(panel.recorded, [])
    }
}

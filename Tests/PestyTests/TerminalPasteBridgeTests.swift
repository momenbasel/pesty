import AppKit
import XCTest
@testable import Pesty

@MainActor
final class TerminalPasteBridgeTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var bridge: TerminalPasteBridge!
    private let monitor = ClipboardMonitor()

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: .init("pesty-tests-\(UUID().uuidString)"))
        bridge = TerminalPasteBridge(pasteboard: pasteboard)
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
    }

    private func tiffData() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.tiffRepresentation!
    }

    func testImageOnlyClipboardGetsFileURLAndPNG() throws {
        pasteboard.clearContents()
        pasteboard.setData(tiffData(), forType: .tiff)
        let change = try XCTUnwrap(bridge.addFileURL(monitor: monitor))
        XCTAssertEqual(change, pasteboard.changeCount)
        XCTAssertEqual(monitor.suppressUntilChangeCount, change)

        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let url = try XCTUnwrap(urls?.first)
        XCTAssertFalse(url.path.contains(" "))
        XCTAssertNotNil(NSBitmapImageRep(data: try Data(contentsOf: url)))
        XCTAssertNotNil(pasteboard.data(forType: .png))
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        XCTAssertNil(bridge.addFileURL(monitor: monitor), "a second call leaves its own write alone")
    }

    func testRestoreRemovesTheFileURL() throws {
        pasteboard.clearContents()
        pasteboard.setData(tiffData(), forType: .tiff)
        XCTAssertNotNil(bridge.addFileURL(monitor: monitor))
        bridge.restore(monitor: monitor)
        let types = pasteboard.types ?? []
        XCTAssertTrue(types.contains(.tiff))
        XCTAssertFalse(types.contains(.fileURL))
        XCTAssertFalse(types.contains(TerminalPasteBridge.markerType))
    }

    func testRestoreLeavesANewerCopyAlone() {
        pasteboard.clearContents()
        pasteboard.setData(tiffData(), forType: .tiff)
        XCTAssertNotNil(bridge.addFileURL(monitor: monitor))
        pasteboard.clearContents()
        pasteboard.setString("newer", forType: .string)
        bridge.restore(monitor: monitor)
        XCTAssertEqual(pasteboard.string(forType: .string), "newer")
    }

    func testTextAndFilesAndConcealedAreLeftAlone() {
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        XCTAssertNil(bridge.addFileURL(monitor: monitor))

        pasteboard.clearContents()
        pasteboard.setData(tiffData(), forType: .tiff)
        pasteboard.setString("caption", forType: .string)
        XCTAssertNil(bridge.addFileURL(monitor: monitor))

        pasteboard.clearContents()
        pasteboard.setData(tiffData(), forType: .tiff)
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        XCTAssertNil(bridge.addFileURL(monitor: monitor))

        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a.png") as NSURL])
        XCTAssertNil(bridge.addFileURL(monitor: monitor))
    }
}

import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Pesty

@MainActor
final class PasteStackTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var stack: PasteStack!

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: .init("pesty-stack-\(UUID().uuidString)"))
        stack = PasteStack(pasteboard: pasteboard)
    }

    override func tearDown() async throws { pasteboard.releaseGlobally() }

    private var clipboard: String? { pasteboard.string(forType: .string) }

    /// What a copy in another app does: replace the clipboard, then have the
    /// monitor hand the clip to the stack.
    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        stack.append([ClipItem(type: .text, text: text)])
    }

    private func paste() async throws -> String? {
        let pasted = clipboard
        stack.pasteObserved()
        try await Task.sleep(for: PasteStack.readInterval + .milliseconds(80))
        return pasted
    }

    func testPastesInTheOrderOfCopyingThenEnds() async throws {
        stack.start()
        for text in ["A", "B", "C"] { copy(text) }
        XCTAssertEqual(clipboard, "A")
        var pasted: [String?] = []
        for _ in 0..<3 { pasted.append(try await paste()) }
        XCTAssertEqual(pasted, ["A", "B", "C"])
        XCTAssertFalse(stack.isActive)
        XCTAssertEqual(clipboard, "C")
    }

    func testTwoQuickPastesMoveOnOnlyOnce() async throws {
        stack.start()
        for text in ["A", "B", "C"] { copy(text) }
        stack.pasteObserved()
        stack.pasteObserved()
        try await Task.sleep(for: PasteStack.readInterval + .milliseconds(80))
        XCTAssertEqual(clipboard, "B")
    }

    func testCopyingWhileAPasteIsBeingReadLosesNothing() async throws {
        stack.start()
        for text in ["A", "B"] { copy(text) }
        stack.pasteObserved()
        copy("C")
        try await Task.sleep(for: PasteStack.readInterval + .milliseconds(80))
        XCTAssertEqual(stack.entries.compactMap(\.clip.text), ["A", "B", "C"])
        XCTAssertEqual(clipboard, "A")
    }

    func testAForeignPasteLeavesTheStackAloneAndTheNextClipReturns() async throws {
        stack.start()
        for text in ["A", "B"] { copy(text) }
        pasteboard.clearContents()
        pasteboard.setString("password", forType: .string)
        XCTAssertFalse(stack.ownsPasteboard)
        stack.pasteObserved()
        XCTAssertEqual(clipboard, "password")
        try await Task.sleep(for: PasteStack.rearmInterval + .milliseconds(80))
        XCTAssertEqual(clipboard, "A")
        XCTAssertEqual(stack.entries.count, 2)
    }

    func testReorderingAndRemovingKeepTheClipboardInStep() {
        stack.start()
        for text in ["A", "B", "C"] { copy(text) }
        stack.makeNext(stack.entries[2].id)
        XCTAssertEqual(clipboard, "C")
        stack.reverse()
        XCTAssertEqual(stack.entries.compactMap(\.clip.text), ["B", "A", "C"])
        XCTAssertEqual(clipboard, "B")
        stack.remove(stack.entries[0].id)
        XCTAssertEqual(clipboard, "A")
        stack.skip()
        XCTAssertEqual(clipboard, "C")
    }

    func testNothingIsCollectedOrWrittenWhileInactive() {
        copy("A")
        XCTAssertTrue(stack.entries.isEmpty)
        XCTAssertFalse(stack.ownsPasteboard)
        stack.pasteObserved()
        XCTAssertEqual(clipboard, "A")
    }

    func testReportsItsWritesSoTheyAreNotCapturedAsCopies() {
        var writes: [Int] = []
        stack.onWrite = { writes.append($0) }
        stack.start()
        copy("A")
        XCTAssertEqual(writes, [pasteboard.changeCount])
    }

    func testTheTerminalBridgeKeepsTheMarker() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bridge = TerminalPasteBridge(pasteboard: pasteboard)
        let monitor = ClipboardMonitor()
        pasteboard.clearContents()
        pasteboard.setData(rep.tiffRepresentation, forType: .tiff)
        pasteboard.setString("mark", forType: PasteStack.markerType)
        XCTAssertNotNil(bridge.addFileURL(monitor: monitor))
        XCTAssertEqual(pasteboard.string(forType: PasteStack.markerType), "mark")
        bridge.restore(monitor: monitor)
        XCTAssertEqual(pasteboard.string(forType: PasteStack.markerType), "mark")
    }

    func testRecognizesPasteOnAnyLayout() {
        XCTAssertTrue(PasteStack.isPaste(characters: "v", keyCode: kVK_ANSI_V, flags: .command))
        XCTAssertTrue(PasteStack.isPaste(characters: "V", keyCode: kVK_ANSI_V, flags: [.command, .shift, .option]))
        XCTAssertTrue(PasteStack.isPaste(characters: "v", keyCode: kVK_ANSI_Period, flags: .command))
        XCTAssertTrue(PasteStack.isPaste(characters: "м", keyCode: kVK_ANSI_V, flags: .command))
        XCTAssertFalse(PasteStack.isPaste(characters: "k", keyCode: kVK_ANSI_V, flags: .command))
        XCTAssertFalse(PasteStack.isPaste(characters: "v", keyCode: kVK_ANSI_V, flags: []))
        XCTAssertFalse(PasteStack.isPaste(characters: "v", keyCode: kVK_ANSI_V, flags: [.command, .control]))
    }
}

import XCTest
@testable import Pesty

@MainActor
final class ClipDatabaseTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func reopen() -> ClipboardStore { ClipboardStore(baseDirectory: dir) }

    func testHistoryAndPinboardsSurviveRelaunchInOrder() {
        let store = reopen()
        let a = ClipItem(type: .text, text: "alpha")
        let b = ClipItem(type: .link, text: "https://example.com")
        store.addCaptured(a)
        store.addCaptured(b)
        let board = store.addPinboard(name: "Work", colorHex: "#112233")
        store.saveToPinboard(a, boardID: board.id)
        store.saveNow()

        let again = reopen()
        XCTAssertEqual(again.history.map(\.text), ["https://example.com", "alpha"])
        XCTAssertEqual(again.pinboards.map(\.name), ["Work"])
        XCTAssertEqual(again.pinboards.first?.colorHex, "#112233")
        XCTAssertEqual(again.pinboards.first?.items.map(\.text), ["alpha"])
    }

    func testBackgroundSaveReachesDisk() {
        let store = reopen()
        store.addCaptured(ClipItem(type: .text, text: "queued"))
        store.saveInBackground()
        store.flushPendingWrites()
        XCTAssertEqual(reopen().history.map(\.text), ["queued"])
    }

    func testDeletionsAndRemovedPinboardsArePersisted() {
        let store = reopen()
        let keep = ClipItem(type: .text, text: "keep")
        let drop = ClipItem(type: .text, text: "drop")
        store.addCaptured(keep)
        store.addCaptured(drop)
        let board = store.addPinboard(name: "Temp")
        store.saveNow()

        store.delete(store.history.first { $0.text == "drop" }!, permanently: true)
        store.deletePinboard(board.id)
        store.saveNow()

        let again = reopen()
        XCTAssertEqual(again.history.map(\.text), ["keep"])
        XCTAssertTrue(again.pinboards.isEmpty)
    }

    func testEditedClipIsRewritten() {
        let store = reopen()
        store.addCaptured(ClipItem(type: .text, text: "before"))
        store.saveNow()
        store.setTitle("Renamed", for: store.history[0])
        store.saveNow()
        XCTAssertEqual(reopen().history.first?.customTitle, "Renamed")
    }

    func testStoreJSONIsMigratedOnceAndKeptAsBackup() throws {
        let items = [ClipItem(type: .text, text: "from json", createdAt: Date(timeIntervalSince1970: 2)),
                     ClipItem(type: .text, text: "older", createdAt: Date(timeIntervalSince1970: 1))]
        let snap = ClipStorePersistence.Snapshot(
            history: items, pinboards: [Pinboard(name: "Board", items: [ClipItem(type: .text, text: "pinned")])])
        let json = dir.appendingPathComponent("store.json")
        try JSONEncoder().encode(snap).write(to: json)

        let store = reopen()
        XCTAssertEqual(store.history.map(\.text), ["from json", "older"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
        let backup = dir.appendingPathComponent(ClipStorePersistence.migratedJSONName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))

        let again = reopen()
        XCTAssertEqual(again.history.map(\.text), ["from json", "older"])
        XCTAssertEqual(again.pinboards.first?.items.map(\.text), ["pinned"])
    }
}

import UniformTypeIdentifiers
import XCTest
@testable import Pesty

@MainActor
final class PinboardOrderTests: XCTestCase {
    private func makeStore() -> ClipboardStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-order-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return ClipboardStore(baseDirectory: directory)
    }

    /// A pinboard on screen holding "0"..."4" in that order.
    private func makeBoardStore() -> ClipboardStore {
        let store = makeStore()
        let board = store.addPinboard(name: "Board")
        for index in (0..<5).reversed() {
            XCTAssertTrue(store.saveToPinboard(ClipItem(type: .text, text: "\(index)"), boardID: board.id))
        }
        store.source = .pinboard(board.id)
        return store
    }

    private func texts(_ store: ClipboardStore) -> String {
        store.visibleItems.compactMap(\.text).joined()
    }

    private func ids(_ store: ClipboardStore, _ indexes: Int...) -> Set<UUID> {
        Set(indexes.map { store.visibleItems[$0].id })
    }

    func testTabTakesThePlaceOfTheOneItIsDroppedOn() {
        let store = makeStore()
        let boards = ["A", "B", "C", "D"].map { store.addPinboard(name: $0) }
        store.movePinboard(boards[0].id, toPlaceOf: boards[2].id)
        XCTAssertEqual(store.pinboards.map(\.name), ["B", "C", "A", "D"])
        store.movePinboard(boards[3].id, toPlaceOf: boards[1].id)
        XCTAssertEqual(store.pinboards.map(\.name), ["D", "B", "C", "A"])
        store.movePinboard(boards[0].id, toPlaceOf: boards[0].id)
        XCTAssertEqual(store.pinboards.map(\.name), ["D", "B", "C", "A"])
    }

    func testCardsMoveToTheMarkedGap() {
        let store = makeBoardStore()
        store.moveClips(ids(store, 0), to: 3)
        XCTAssertEqual(texts(store), "12034")
        store.moveClips(ids(store, 4), to: 0)
        XCTAssertEqual(texts(store), "41203")
        store.moveClips(ids(store, 1), to: 5)
        XCTAssertEqual(texts(store), "42031")
    }

    func testDroppingACardBesideItselfChangesNothing() {
        let store = makeBoardStore()
        store.moveClips(ids(store, 2), to: 2)
        store.moveClips(ids(store, 2), to: 3)
        XCTAssertEqual(texts(store), "01234")
    }

    func testASelectionMovesAsABlock() {
        let store = makeBoardStore()
        store.moveClips(ids(store, 0, 3), to: 5)
        XCTAssertEqual(texts(store), "12403")
    }

    func testOrderSurvivesAReload() {
        let store = makeBoardStore()
        store.addPinboard(name: "Second")
        store.moveClips(ids(store, 0), to: 5)
        store.movePinboard(store.pinboards[1].id, toPlaceOf: store.pinboards[0].id)
        store.saveNow()
        let reloaded = ClipboardStore(baseDirectory: store.dataDirectory)
        XCTAssertEqual(reloaded.pinboards.map(\.name), ["Second", "Board"])
        XCTAssertEqual(reloaded.pinboards[1].items.compactMap(\.text).joined(), "12340")
    }

    func testOnlyAWholePinboardCanBeSorted() {
        let store = makeBoardStore()
        store.searchText = "1"
        XCTAssertFalse(store.canReorderClips)
        store.searchText = ""
        store.typeFilter = .text
        XCTAssertFalse(store.canReorderClips)
        store.typeFilter = nil
        XCTAssertTrue(store.canReorderClips)
        store.source = .history
        XCTAssertFalse(store.canReorderClips)
    }

    func testPinningTheSameContentTwiceReportsIt() {
        let store = makeStore()
        let board = store.addPinboard(name: "Board")
        let item = ClipItem(type: .text, text: "once")
        XCTAssertTrue(store.saveToPinboard(item, boardID: board.id))
        XCTAssertFalse(store.saveToPinboard(item, boardID: board.id))
        XCTAssertEqual(store.pinboards[0].items.count, 1)
    }

    func testInsertionIndexFollowsThePointer() {
        let slot = Theme.cardWidth + Theme.cardSpacing
        let firstCenter = Theme.cardStripHorizontalPadding + Theme.cardWidth / 2
        XCTAssertEqual(PinboardStripDrop.insertionIndex(atX: 0, count: 5), 0)
        XCTAssertEqual(PinboardStripDrop.insertionIndex(atX: firstCenter - 10, count: 5), 0)
        XCTAssertEqual(PinboardStripDrop.insertionIndex(atX: firstCenter + 10, count: 5), 1)
        XCTAssertEqual(PinboardStripDrop.insertionIndex(atX: firstCenter + 3 * slot - 10, count: 5), 3)
        XCTAssertEqual(PinboardStripDrop.insertionIndex(atX: 9999, count: 5), 5)
    }

    func testDraggedCardCarriesItsContentAndPestysMarker() {
        let store = makeBoardStore()
        store.select(store.visibleItems[1].id)
        store.extendSelection(to: store.visibleItems[2].id)
        let provider = BarDrag.shared.begin(store.visibleItems[1], in: store)
        defer { BarDrag.shared.end() }
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.pestyClip.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier))
        XCTAssertEqual(BarDrag.shared.clips.compactMap(\.text), ["1", "2"])

        _ = BarDrag.shared.begin(store.visibleItems[4], in: store)
        XCTAssertEqual(BarDrag.shared.clips.compactMap(\.text), ["4"])
    }
}

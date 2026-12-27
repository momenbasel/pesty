import SwiftUI
import XCTest
@testable import Pesty

@MainActor
final class ClipOrganizationTests: XCTestCase {
    private func makeStore() -> ClipboardStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-organization-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return ClipboardStore(baseDirectory: directory)
    }

    func testCardTitleOnlyOverridesTheTypeWhenNonempty() {
        for type in ClipType.allCases {
            var item = ClipItem(type: type, customTitle: " \n")
            XCTAssertEqual(item.cardTitle, type.label)
            item.customTitle = "  Personal  "
            XCTAssertEqual(item.cardTitle, "Personal")
            XCTAssertEqual(item.displayTitle, "Personal")
        }
        let files = ClipItem(type: .file, fileURLs: ["file:///tmp/a", "file:///tmp/b"])
        XCTAssertEqual(files.cardTitle, String(localized: "\(files.fileURLs.count) files"))
    }

    func testRenamePreservesLinkHostAndFileName() {
        let link = ClipItem(type: .link, text: "https://example.com/product", customTitle: "Docs")
        let file = ClipItem(type: .file, fileURLs: ["file:///tmp/report.pdf"], customTitle: "Latest")
        XCTAssertEqual(link.contentTitle, "example.com")
        XCTAssertEqual(file.contentTitle, "report.pdf")
        XCTAssertEqual(link.cardTitle, "Docs")
        XCTAssertEqual(file.cardTitle, "Latest")
    }

    func testRenameAndResetPreserveClipboardContentAndRepairSearchSelection() {
        let store = makeStore()
        let first = ClipItem(type: .text, text: "Message")
        let second = ClipItem(type: .text, text: "Brand draft")
        store.addCaptured(second)
        store.addCaptured(first)
        store.setTitle(" Brand ", for: first)
        store.searchText = "brand"
        store.selectFirst()
        XCTAssertEqual(store.selectedItem?.cardTitle, "Brand")
        XCTAssertEqual(store.selectedItem?.plainText, "Message")
        store.setTitle("   ", for: first)
        XCTAssertNil(store.history.first?.customTitle)
        XCTAssertEqual(store.history.first?.cardTitle, first.type.label)
        XCTAssertEqual(store.selectedID, second.id)
        XCTAssertEqual(store.selectedItems, [second])
    }

    func testFilteredRenameRetainsSurvivingSelectionAndAnchor() {
        let store = makeStore()
        let a = ClipItem(type: .text, text: "A", customTitle: "Match")
        let b = ClipItem(type: .text, text: "B", customTitle: "Match")
        let c = ClipItem(type: .text, text: "C", customTitle: "Match")
        for item in [c, b, a] { store.addCaptured(item) }
        store.searchText = "match"
        store.select(b.id)
        store.toggleSelection(c.id)
        XCTAssertEqual(store.selectedID, c.id)
        store.setTitle("Hidden", for: c)
        XCTAssertEqual(store.selectedID, b.id)
        XCTAssertEqual(store.selectedItems, [b])
        XCTAssertTrue(store.multiSelectedIDs.isEmpty)
        store.extendSelection(by: -1)
        XCTAssertEqual(store.selectedItems, [a, b])
    }

    func testClearHistoryRequiresConfirmationAndPreservesPinboardSelection() throws {
        let store = makeStore()
        let item = ClipItem(type: .text, text: "Saved")
        let deleted = ClipItem(type: .text, text: "Earlier")
        store.addCaptured(item)
        store.addCaptured(deleted)
        store.delete(deleted)
        let board = store.addPinboard(name: "Replies")
        store.saveToPinboard(item, boardID: board.id)
        store.source = .pinboard(board.id)
        store.selectFirst()
        let pinned = try XCTUnwrap(store.selectedItem)
        var prompts = 0
        let cancelled = store.clearHistory { count, undo in
            prompts += 1
            XCTAssertEqual(count, 1)
            XCTAssertTrue(undo)
            return false
        }
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(store.history, [item])
        XCTAssertTrue(store.hasUndoableDeletion)
        XCTAssertEqual(store.clearHistory { _, _ in true }, .removed)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertFalse(store.undoLastDelete())
        XCTAssertEqual(store.selectedItem, pinned)
    }

    func testDeletingPinboardCanBeCancelledAndDoesNotDeleteHistory() {
        let store = makeStore()
        let item = ClipItem(type: .text, text: "Saved")
        store.addCaptured(item)
        let board = store.addPinboard(name: "Replies")
        store.saveToPinboard(item, boardID: board.id)
        store.source = .pinboard(board.id)
        store.selectFirst()
        var prompts = 0
        let cancelled = store.deletePinboard(board.id) { target, undo in
            prompts += 1
            XCTAssertEqual(target.name, "Replies")
            XCTAssertEqual(target.items.count, 1)
            XCTAssertFalse(undo)
            return false
        }
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(store.pinboards.count, 1)
        XCTAssertEqual(store.deletePinboard(board.id) { _, _ in true }, .removed)
        XCTAssertTrue(store.pinboards.isEmpty)
        XCTAssertEqual(store.history, [item])
        XCTAssertEqual(store.source, .history)
        XCTAssertEqual(store.selectedItem, item)
    }

    func testCollectionChangedDuringConfirmationIsKept() {
        let store = makeStore()
        let item = ClipItem(type: .text, text: "Old")
        let incoming = ClipItem(type: .text, text: "New")
        store.addCaptured(item)
        let historyResult = store.clearHistory { _, _ in
            store.addCaptured(incoming)
            return true
        }
        XCTAssertEqual(historyResult, .changed)
        XCTAssertEqual(store.history, [incoming, item])
        let board = store.addPinboard(name: "Replies")
        let boardResult = store.deletePinboard(board.id) { _, _ in
            store.saveToPinboard(item, boardID: board.id)
            return true
        }
        XCTAssertEqual(boardResult, .changed)
        XCTAssertEqual(store.pinboards.first?.items.first?.text, "Old")
    }

    func testCollectionAlertsDefaultToCancelAndWarnAboutPendingUndo() {
        _ = NSApplication.shared
        for boardName in [nil, "Replies"] as [String?] {
            let alert = AppController.collectionDeletionAlert(boardName: boardName, count: 2, pendingUndo: true)
            XCTAssertEqual(alert.buttons.count, 2)
            XCTAssertEqual(alert.buttons[0].title, String(localized: "Cancel"))
            XCTAssertTrue(alert.window.defaultButtonCell === alert.buttons[0].cell)
            XCTAssertTrue(alert.buttons[1].hasDestructiveAction)
            XCTAssertTrue(alert.buttons[1].keyEquivalent.isEmpty)
            XCTAssertTrue(alert.informativeText.contains(String(localized: "You will also lose Undo for all recent deletions.")))
        }
    }

    func testRetentionLabelPreservesOlderCustomIntervals() {
        let days = 5
        XCTAssertEqual(HistoryRetentionPreset.title(forDays: days), String(localized: "\(days) days"))
        XCTAssertEqual(HistoryRetentionPreset.title(forDays: 7), HistoryRetentionPreset.week.title)
        XCTAssertEqual(HistoryRetentionPreset.title(forDays: 0), HistoryRetentionPreset.forever.title)
    }

    func testPinboardEditsSurviveReloadWithoutEditingHistory() throws {
        let store = makeStore()
        let item = ClipItem(type: .text, text: "Message")
        store.addCaptured(item)
        let board = store.addPinboard(name: "Replies")
        store.saveToPinboard(item, boardID: board.id)
        store.source = .pinboard(board.id)
        let pinned = try XCTUnwrap(store.sourceItems.first)
        store.setTitle("Welcome", for: pinned)
        store.setPinboardColor(board.id, to: .green)
        store.saveNow()
        let reloaded = ClipboardStore(baseDirectory: store.dataDirectory)
        XCTAssertEqual(reloaded.history, [item])
        XCTAssertEqual(reloaded.pinboards.first?.colorHex, PinboardColor.green.rawValue)
        reloaded.source = .pinboard(board.id)
        reloaded.searchText = "welcome"
        XCTAssertEqual(reloaded.visibleItems.first?.id, pinned.id)
        XCTAssertEqual(reloaded.visibleItems.first?.cardTitle, "Welcome")
    }

    func testNewPinboardsPreferUnusedColorsAndHonorExplicitColors() {
        let store = makeStore()
        for choice in PinboardColor.allCases {
            XCTAssertEqual(store.addPinboard(name: choice.name).colorHex, choice.rawValue)
        }
        XCTAssertEqual(store.addPinboard(name: "Extra").colorHex, PinboardColor.blue.rawValue)
        XCTAssertEqual(store.addPinboard(name: "Import", colorHex: "#FEABED").colorHex, "#FEABED")
        let imported = Pinboard(name: "Imported", colorHex: PinboardColor.blue.rawValue.lowercased())
        XCTAssertEqual(PinboardColor.suggested(for: [imported]), .orange)
    }

    func testRetentionPreviewCanSwitchToForeverWithoutPruning() {
        let store = makeStore()
        let old = ClipItem(type: .text, text: "Older", createdAt: Date(timeIntervalSince1970: 0))
        store.addCaptured(old)
        store.addCaptured(ClipItem(type: .text, text: "Today"))
        let before = store.history
        XCTAssertEqual(store.retentionRemovalCount(mode: .timeInterval, limit: 500, days: 30), 1)
        let forever = HistoryRetentionPreset(sliderIndex: HistoryRetentionPreset.forever.sliderIndex)
        XCTAssertEqual(store.retentionRemovalCount(mode: .timeInterval, limit: 500, days: forever.days), 0)
        XCTAssertEqual(store.history, before)
    }

    func testLabelContrastAdaptsToHeaderAndSwatchColors() {
        XCTAssertEqual(Theme.textColor(on: .white), .black)
        XCTAssertEqual(Theme.textColor(on: .yellow), .black)
        XCTAssertEqual(Theme.textColor(on: .black), .white)
        XCTAssertEqual(Theme.textColor(on: Color(white: 0.1)), .white)
    }
}

import AppKit
import XCTest
@testable import Pesty

@MainActor
final class ImageTextTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func png(_ text: String) throws -> Data {
        let image = NSImage(size: NSSize(width: 900, height: 160), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black
            ]).draw(at: NSPoint(x: 30, y: 50))
            return true
        }
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func wait(until condition: () -> Bool) async throws {
        // Vision may have to load its model first, which can take half a minute
        // the first time on a Mac.
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    func testVisionReadsAScreenshotsText() async throws {
        let url = try directory().appendingPathComponent("shot.png")
        try png("Rechnung 4711 offen").write(to: url)
        let result = await ImageTextRecognizer.text(in: url)
        let text = try XCTUnwrap(result)
        XCTAssertTrue(text.contains("4711"), text)
        XCTAssertTrue(text.lowercased().contains("rechnung"), text)
    }

    func testAnUnreadableImageIsNotTheSameAsOneWithoutText() async throws {
        let url = try directory().appendingPathComponent("broken.png")
        try Data("no image".utf8).write(to: url)
        let result = await ImageTextRecognizer.text(in: url)
        XCTAssertNil(result)
    }

    func testLanguagesFollowTheUserAndAlwaysIncludeEnglish() {
        let supported = ["en-US", "fr-FR", "de-DE", "zh-Hans"]
        XCTAssertEqual(ImageTextRecognizer.languages(preferred: ["de-AT", "zh-Hans-CN"], supported: supported),
                       ["de-DE", "zh-Hans", "en-US"])
        XCTAssertEqual(ImageTextRecognizer.languages(preferred: ["xx"], supported: supported), ["en-US"])
    }

    func testSearchFindsAnImageByItsTextUntilTheClipIsDeleted() async throws {
        let store = ClipboardStore(baseDirectory: try directory())
        let name = try XCTUnwrap(store.storeImageData(try png("Fehler 0815")))
        let image = ClipItem(type: .image, imageFileName: name, imageHash: "hash")
        store.addCaptured(ClipItem(type: .text, text: "other"))
        store.addCaptured(image)
        store.imageText.start()
        store.readText(in: image)
        try await wait { !store.imageText.texts.isEmpty }

        store.searchText = "0815"
        XCTAssertEqual(store.visibleItems.map(\.id), [image.id])

        store.imageText.flush()
        let reloaded = ClipboardStore(baseDirectory: store.dataDirectory)
        XCTAssertEqual(reloaded.imageText.texts, store.imageText.texts)

        store.searchText = ""
        store.delete(image)
        store.saveNow()
        XCTAssertTrue(store.imageText.texts.isEmpty)
        XCTAssertTrue(ClipboardStore(baseDirectory: store.dataDirectory).imageText.texts.isEmpty)

        // Undo brings the clip back, and with it its text.
        XCTAssertTrue(store.undoLastDelete())
        store.saveNow()
        try await wait { !store.imageText.texts.isEmpty }
    }

    func testCopyingTextUsesTheIndexAndWorksWithoutIt() async throws {
        actor Counter { var count = 0; func up() { count += 1 } }
        let counter = Counter()
        let index = ImageTextIndex(texts: ["image:known": "Known"],
                                   recognize: { _ in await counter.up(); return "Fresh" }, persist: { _ in })
        let url = URL(fileURLWithPath: "/x.png")
        let known = ClipItem(type: .image, imageFileName: "a.png", imageHash: "known")
        let new = ClipItem(type: .image, imageFileName: "b.png", imageHash: "new")
        var text = await index.text(for: known, url: url)
        XCTAssertEqual(text, "Known")
        var count = await counter.count
        XCTAssertEqual(count, 0)
        // Not started: searching images is off, and nothing may be kept.
        text = await index.text(for: new, url: url)
        XCTAssertEqual(text, "Fresh")
        count = await counter.count
        XCTAssertEqual(count, 1)
        XCTAssertFalse(index.hasRead(new))
        text = await index.text(for: new, url: nil)
        XCTAssertNil(text)
    }

    func testTextOfSeveralPicturesIsJoinedAndUnreadableOnesAreLeftOut() async throws {
        let store = ClipboardStore(baseDirectory: try directory())
        func picture(_ data: Data, _ hash: String) throws -> ClipItem {
            ClipItem(type: .image, imageFileName: try XCTUnwrap(store.storeImageData(data)), imageHash: hash)
        }
        let first = try picture(try png("Alpha 11"), "1"), second = try picture(try png("Beta 22"), "2")
        let empty = try picture(try png(""), "3"), broken = try picture(Data("no image".utf8), "4")
        var text = await store.textInPictures(of: [first, empty, broken, second])
        XCTAssertEqual(text, "Alpha 11\n\nBeta 22")
        text = await store.textInPictures(of: [empty])
        XCTAssertEqual(text, "")
        text = await store.textInPictures(of: [broken])
        XCTAssertNil(text)
    }

    func testEachImageIsReadOnceAndNothingIsReadWhileOff() async throws {
        actor Counter { var urls: [URL] = []; func add(_ url: URL) { urls.append(url) } }
        let counter = Counter()
        let index = ImageTextIndex(texts: [:], recognize: { await counter.add($0); return "Text" }, persist: { _ in })
        let url = URL(fileURLWithPath: "/x.png")
        let a = ClipItem(type: .image, imageFileName: "a.png", imageHash: "same")
        let copy = ClipItem(type: .image, imageFileName: "b.png", imageHash: "same")
        index.enqueue(a, url: url)
        XCTAssertTrue(index.texts.isEmpty)
        index.start()
        index.enqueue(a, url: url)
        index.enqueue(copy, url: url)
        try await wait { index.searchText(for: copy) == "text" }
        index.enqueue(a, url: url)
        let count = await counter.urls.count
        XCTAssertEqual(count, 1)
        index.stopAndClear()
        XCTAssertNil(index.searchText(for: a))
    }
}

import XCTest
@testable import Pesty

final class SwiftDataStoreTests: XCTestCase {
    func testJSONImportKeepsHistoryAndPinnedCopyIndependent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")
        let json = dir.appendingPathComponent("store.json")
        let empty = SwiftDataStore.Snapshot(history: [], pinboards: [])
        let item = ClipItem(type: .file, fileURLs: ["file:///example"], customTitle: "Example")
        let board = Pinboard(name: "Files", items: [item])
        var expected = SwiftDataStore.Snapshot(history: [item], pinboards: [board])
        try SwiftDataStore.save(expected, to: json)
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        expected.history[0].customTitle = "Updated"
        try SwiftDataStore.save(expected, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        try SwiftDataStore.save(empty, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), empty)
        XCTAssertEqual(try SwiftDataStore.read(json)?.history, [item])
    }

    func testMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")
        let json = dir.appendingPathComponent("store.json")
        let clip = ClipItem(type: .richText, text: "Grüße", rtfData: Data([0,1,2]))
        let image = ClipItem(type: .image, imageFileName: "abc.png")
        var snapshot = SwiftDataStore.Snapshot(history: [clip,image], pinboards: [
            Pinboard(name: "Empty"), Pinboard(name: "Board", items: [image,clip])])
        try SwiftDataStore.save(snapshot, to: json)
        let backup = try Data(contentsOf: json)
        XCTAssertEqual(try SwiftDataStore.read(url), snapshot)
        XCTAssertEqual(try SwiftDataStore.read(url), snapshot)
        snapshot.history.removeFirst()
        snapshot.pinboards.reverse()
        snapshot.pinboards[0].items.removeLast()
        try SwiftDataStore.save(snapshot, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), snapshot)
        XCTAssertEqual(try Data(contentsOf: json), backup)
        let empty = SwiftDataStore.Snapshot(history: [], pinboards: [])
        try SwiftDataStore.save(empty, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), empty)
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try SwiftDataStore.read(url))
        XCTAssertThrowsError(try SwiftDataStore.save(empty, to: url))
    }
}

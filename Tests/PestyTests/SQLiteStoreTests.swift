import XCTest
@testable import Pesty

final class SQLiteStoreTests: XCTestCase {
    func testMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.sqlite")
        let json = dir.appendingPathComponent("store.json")
        let clip = ClipItem(type: .richText, text: "Grüße", rtfData: Data([0,1,2]))
        let image = ClipItem(type: .image, imageFileName: "abc.png")
        var snapshot = SQLiteStore.Snapshot(history: [clip,image], pinboards: [
            Pinboard(name: "Empty"), Pinboard(name: "Board", items: [image,clip])])
        try SQLiteStore.save(snapshot, to: json)
        let backup = try Data(contentsOf: json)
        XCTAssertEqual(try SQLiteStore.read(url), snapshot)
        XCTAssertEqual(try SQLiteStore.read(url), snapshot)
        snapshot.history.removeFirst()
        snapshot.pinboards.reverse()
        snapshot.pinboards[0].items.removeLast()
        try SQLiteStore.save(snapshot, to: url)
        XCTAssertEqual(try SQLiteStore.read(url), snapshot)
        XCTAssertEqual(try Data(contentsOf: json), backup)
        let empty = SQLiteStore.Snapshot(history: [], pinboards: [])
        try SQLiteStore.save(empty, to: url)
        XCTAssertEqual(try SQLiteStore.read(url), empty)
        try Data("invalid".utf8).write(to: url)
        XCTAssertThrowsError(try SQLiteStore.read(url))
        XCTAssertThrowsError(try SQLiteStore.save(empty, to: url))
    }
}

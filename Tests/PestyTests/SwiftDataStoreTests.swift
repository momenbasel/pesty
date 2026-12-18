import XCTest
import SQLite3
@testable import Pesty

final class SwiftDataStoreTests: XCTestCase {
    func testSQLiteTakesPriorityAndIsOnlyImportedOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.sqlite")
        let legacy = dir.appendingPathComponent("store.sqlite")
        let empty = SwiftDataStore.Snapshot(history: [], pinboards: [])
        try SwiftDataStore.save(empty, to: dir.appendingPathComponent("store.json"))
        let item = ClipItem(type: .file, fileURLs: ["file:///example"], customTitle: "Example")
        let board = Pinboard(name: "Files")
        let encoder = PropertyListEncoder()
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        let header = hex(try encoder.encode(board))
        let clip = hex(try encoder.encode(item))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(legacy.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            PRAGMA user_version=1;
            CREATE TABLE entries(board INTEGER, position INTEGER, payload BLOB);
            INSERT INTO entries VALUES (-2,0,X'\(header)'),(-1,0,X'\(clip)'),(0,0,X'\(clip)');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        var expected = SwiftDataStore.Snapshot(history: [item], pinboards: [board])
        expected.pinboards[0].items = [item]
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        expected.history[0].customTitle = "Updated"
        try SwiftDataStore.save(expected, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), expected)
        try SwiftDataStore.save(empty, to: url)
        XCTAssertEqual(try SwiftDataStore.read(url), empty)
        XCTAssertEqual(try LegacySQLite.read(legacy).history, [item])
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

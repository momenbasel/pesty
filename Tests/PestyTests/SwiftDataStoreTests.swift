import XCTest
import SwiftData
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
        try JSONEncoder().encode(expected).write(to: json)
        let store = try SwiftDataStore(url: url)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, expected)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, expected)
        expected.history[0].customTitle = "Updated"
        try store.save(expected)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, expected)
        try store.save(empty)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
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
        try JSONEncoder().encode(snapshot).write(to: json)
        let store = try SwiftDataStore(url: url)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, snapshot)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, snapshot)
        snapshot.history.removeFirst()
        snapshot.pinboards.reverse()
        snapshot.pinboards[0].items.removeLast()
        try store.save(snapshot)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
        let empty = SwiftDataStore.Snapshot(history: [], pinboards: [])
        try store.save(empty)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, empty)
        try JSONEncoder().encode(snapshot).write(to: json)
        XCTAssertEqual(try SwiftDataStore(url: url).snapshot, empty)
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testInvalidSourcesArePreserved() throws {
        let dir = try directory()
        let data = Data("invalid".utf8)
        let json = dir.appendingPathComponent("store.json")
        try data.write(to: json)
        XCTAssertThrowsError(try SwiftDataStore(url: dir.appendingPathComponent("library.sqlite")))
        XCTAssertEqual(try Data(contentsOf: json), data)
        let invalid = dir.appendingPathComponent("invalid.sqlite")
        try data.write(to: invalid)
        XCTAssertThrowsError(try SwiftDataStore(url: invalid))
    }

    func testDriveImportRequiresImagesAndKeepsSharedFiles() throws {
        let drive = try directory()
        let dir = try directory()
        let url = dir.appendingPathComponent("library.sqlite")
        let json = drive.appendingPathComponent("store.json")
        let image = ClipItem(type: .image, imageFileName: "pic.png")
        let value = SwiftDataStore.Snapshot(history: [], pinboards: [Pinboard(name: "Pictures", items: [image])])
        let bytes = try JSONEncoder().encode(value)
        try bytes.write(to: json)
        XCTAssertThrowsError(try SwiftDataStore(url: url, previousDrive: drive))
        try FileManager.default.createDirectory(at: drive.appendingPathComponent("images"), withIntermediateDirectories: true)
        let data = Data([1, 2, 3])
        try data.write(to: drive.appendingPathComponent("images/pic.png"))
        XCTAssertEqual(try SwiftDataStore(url: url, previousDrive: drive).snapshot, value)
        XCTAssertEqual(try Data(contentsOf: json), bytes)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("images/pic.png")), data)
    }

    func testPreviousSchemaAndDriveMergeOnce() throws {
        let url = try directory().appendingPathComponent("library.sqlite")
        let local = ClipItem(type: .text, text: "local")
        try autoreleasepool {
            let config = ModelConfiguration(url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: StoredBoard.self, StoredClip.self, LibraryState.self,
                                               configurations: config)
            let context = ModelContext(container)
            context.insert(LibraryState())
            context.insert(StoredClip(local, boardID: nil, ordinal: 0))
            try context.save()
        }
        let drive = try directory()
        let shared = ClipItem(type: .text, text: "shared")
        let value = SwiftDataStore.Snapshot(history: [shared, local], pinboards: [])
        try JSONEncoder().encode(value).write(to: drive.appendingPathComponent("store.json"))
        let store = try SwiftDataStore(url: url, previousDrive: drive)
        XCTAssertEqual(store.snapshot, value)
        try store.save(.init(history: [], pinboards: []))
        XCTAssertTrue(try SwiftDataStore(url: url, previousDrive: drive).snapshot.history.isEmpty)
    }

    func testCachedSavesAndSyncMetadata() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("library.sqlite")
        let store = try SwiftDataStore(url: url)
        let key = "cksync-shadow"
        let json = dir.appendingPathComponent(key + ".json")
        let shadow = ["clip": "fingerprint"]
        try JSONEncoder().encode(shadow).write(to: json)
        XCTAssertEqual(try store.syncValue([String: String].self, key: key), shadow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: json.path))
        var value = store.snapshot
        for n in 0..<12 {
            value.history.insert(ClipItem(type: .text, text: String(n)), at: 0)
            try store.save(value)
        }
        let reopened = try SwiftDataStore(url: url)
        XCTAssertEqual(reopened.snapshot, value)
        XCTAssertEqual(try reopened.syncValue([String: String].self, key: key), shadow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("store.json").path))
    }
}

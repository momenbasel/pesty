import Foundation
import SQLite3

/// Read-only importer for the original SQLite snapshot format.
enum LegacySQLite {
    enum Failure: Error { case database, invalidStore }

    static func read(_ url: URL) throws -> SwiftDataStore.Snapshot {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db = handle else { throw Failure.database }
        try statement(db, "PRAGMA user_version") { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int(stmt, 0) == 1 else { throw Failure.invalidStore }
        }
        // -2 identifies board headers, -1 history, and other values index boards.
        var snapshot = SwiftDataStore.Snapshot(history: [], pinboards: [])
        let decoder = PropertyListDecoder()
        try statement(db, "SELECT board, position, payload FROM entries ORDER BY board, position") { stmt in
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 2) else { throw Failure.database }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
                let board = Int(sqlite3_column_int64(stmt, 0))
                let index = Int(sqlite3_column_int64(stmt, 1))
                if board == -2 && index == snapshot.pinboards.count {
                    snapshot.pinboards.append(try decoder.decode(Pinboard.self, from: data))
                } else if board == -1 && index == snapshot.history.count {
                    snapshot.history.append(try decoder.decode(ClipItem.self, from: data))
                } else if snapshot.pinboards.indices.contains(board) && index == snapshot.pinboards[board].items.count {
                    snapshot.pinboards[board].items.append(try decoder.decode(ClipItem.self, from: data))
                } else { throw Failure.invalidStore }
            }
        }
        return snapshot
    }

    private static func statement(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let stmt = handle else { throw Failure.database }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

}

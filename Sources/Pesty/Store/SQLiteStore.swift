import Foundation
import SQLite3

/// Local storage only. Never put an open SQLite database in iCloud Drive.
enum SQLiteStore {
    struct Snapshot: Codable, Equatable {
        var history: [ClipItem]
        var pinboards: [Pinboard]
    }

    enum Failure: Error { case database, invalidStore }

    // Board -2 holds ordered pinboard headers, -1 holds history, and
    // nonnegative values index the pinboards in this snapshot.
    static func read(_ url: URL) throws -> Snapshot? {
        let fm = FileManager.default
        let legacy = url.deletingLastPathComponent().appendingPathComponent("store.json")
        guard url.pathExtension == "sqlite", fm.fileExists(atPath: url.path) else {
            guard fm.fileExists(atPath: legacy.path) else { return nil }
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: legacy))
            if url.pathExtension == "sqlite" { try save(snapshot, to: url) }
            return snapshot
        }
        return try transaction(url, writing: false) { db in
            var snapshot = Snapshot(history: [], pinboards: [])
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
    }

    static func save(_ snapshot: Snapshot, to url: URL) throws {
        if url.pathExtension == "json" {
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try write(snapshot, to: url)
            return
        }

        // Publish only a complete database. A crash during migration must
        // leave the legacy JSON eligible for import on the next launch.
        let staging = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(url.lastPathComponent)
        try write(snapshot, to: temporary)
        try fm.moveItem(at: temporary, to: url)
    }

    private static func write(_ snapshot: Snapshot, to url: URL) throws {
        try transaction(url, writing: true) { db in
            try execute(db, "CREATE TEMP TABLE current(board INTEGER, position INTEGER, PRIMARY KEY(board,position)) WITHOUT ROWID")
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try statement(db, """
                INSERT INTO entries VALUES(?,?,?)
                ON CONFLICT(board,position) DO UPDATE SET payload=excluded.payload
                WHERE payload != excluded.payload
                """) { stmt in
                try statement(db, "INSERT INTO current VALUES(?,?)") { mark in
                    func insert<T: Encodable>(_ value: T, board: Int, index: Int) throws {
                        let data = try encoder.encode(value)
                        for s in [stmt, mark] {
                            sqlite3_reset(s)
                            sqlite3_bind_int64(s, 1, Int64(board))
                            sqlite3_bind_int64(s, 2, Int64(index))
                        }
                        try data.withUnsafeBytes { bytes in
                            defer { sqlite3_clear_bindings(stmt) }
                            guard sqlite3_bind_blob64(stmt, 3, bytes.baseAddress, UInt64(bytes.count), nil) == SQLITE_OK,
                                  sqlite3_step(stmt) == SQLITE_DONE, sqlite3_step(mark) == SQLITE_DONE else { throw Failure.database }
                        }
                    }
                    for (i, clip) in snapshot.history.enumerated() { try insert(clip, board: -1, index: i) }
                    for (i, board) in snapshot.pinboards.enumerated() {
                        var header = board
                        header.items = []
                        try insert(header, board: -2, index: i)
                        for (j, clip) in board.items.enumerated() { try insert(clip, board: i, index: j) }
                    }
                }
            }
            try execute(db, "DELETE FROM entries WHERE (board,position) NOT IN (SELECT board,position FROM current)")
        }
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
    }

    private static func statement(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let stmt = handle else { throw Failure.database }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    private static func transaction<T>(_ url: URL, writing: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        let fm = FileManager.default
        let fresh = !fm.fileExists(atPath: url.path)
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        let flags = writing ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let db = handle else { throw Failure.database }
        if writing { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        sqlite3_busy_timeout(db, 1000)
        if writing { try execute(db, "PRAGMA secure_delete=ON") }
        try execute(db, writing ? "BEGIN IMMEDIATE" : "BEGIN")
        if fresh {
            try execute(db, """
                CREATE TABLE entries(board INTEGER, position INTEGER, payload BLOB NOT NULL,
                    PRIMARY KEY(board,position)) WITHOUT ROWID;
                PRAGMA user_version=1;
                """)
        }
        try statement(db, "PRAGMA user_version") { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int(stmt, 0) == 1 else { throw Failure.invalidStore }
        }
        let value = try body(db)
        try execute(db, "COMMIT")
        return value
    }
}

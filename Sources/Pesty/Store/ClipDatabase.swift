import Foundation
import SQLite3

/// The on-disk store for history and pinboards: one SQLite file in WAL mode.
///
/// Each clip is one row, so a capture writes one row plus the container's id
/// order (16 bytes per clip) instead of re-encoding the whole history. Every
/// call runs on the caller's thread; `ClipboardStore` serialises them on its
/// own I/O queue.
final class ClipDatabase: @unchecked Sendable {
    static let historyContainer = "history"

    struct ContainerRow: Equatable, Sendable {
        var key: String          // "history" or a pinboard UUID string
        var order: Int           // -1 for history, then pinboard order
        var name: String?
        var colorHex: String?
        var ids: [UUID]
    }


    /// One batch of changes, applied in a single transaction.
    struct Changes: Sendable {
        var upserts: [(container: String, id: UUID, data: Data)] = []
        var deletes: [(container: String, id: UUID)] = []
        var containers: [ContainerRow] = []
        var removedContainers: [String] = []
        var replaceAll = false

        var isEmpty: Bool {
            upserts.isEmpty && deletes.isEmpty && containers.isEmpty
                && removedContainers.isEmpty && !replaceAll
        }
    }

    enum DBError: Error { case open(String), sql(String) }

    private var db: OpaquePointer?
    let url: URL

    init(url: URL) throws {
        self.url = url
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw DBError.open(msg)
        }
        db = handle
        try exec("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            PRAGMA cache_size=-512;
            CREATE TABLE IF NOT EXISTS clips(
                container TEXT NOT NULL,
                id TEXT NOT NULL,
                data BLOB NOT NULL,
                UNIQUE(container, id)
            );
            CREATE TABLE IF NOT EXISTS containers(
                container TEXT PRIMARY KEY,
                ord INTEGER NOT NULL,
                name TEXT,
                color TEXT,
                ids BLOB NOT NULL
            );
            """)
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    deinit {
        for stmt in statements.values { sqlite3_finalize(stmt) }
        sqlite3_close(db)
    }

    var isEmpty: Bool {
        (try? scalarInt("SELECT COUNT(*) FROM containers")) == 0
    }

    /// Reads every container row, then hands each clip row to `clip` without
    /// copying its bytes; the buffer is only valid during the call.
    func read(clip: (_ container: String, _ id: UUID, _ data: Data) -> Void) throws -> [ContainerRow] {
        var containers: [ContainerRow] = []
        try query("SELECT container, ord, name, color, ids FROM containers ORDER BY ord") { stmt in
            containers.append(ContainerRow(
                key: Self.text(stmt, 0) ?? "",
                order: Int(sqlite3_column_int64(stmt, 1)),
                name: Self.text(stmt, 2),
                colorHex: Self.text(stmt, 3),
                ids: Self.uuids(from: Self.blob(stmt, 4))))
        }
        try query("SELECT container, id, data FROM clips") { stmt in
            guard let c = Self.text(stmt, 0), let idText = Self.text(stmt, 1),
                  let id = UUID(uuidString: idText) else { return }
            let n = Int(sqlite3_column_bytes(stmt, 2))
            guard n > 0, let p = sqlite3_column_blob(stmt, 2) else { return }
            clip(c, id, Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: p), count: n, deallocator: .none))
        }
        return containers
    }

    func apply(_ changes: Changes) throws {
        guard !changes.isEmpty else { return }
        try exec("BEGIN IMMEDIATE")
        do {
            if changes.replaceAll {
                try exec("DELETE FROM clips; DELETE FROM containers;")
            }
            for key in changes.removedContainers {
                try run("DELETE FROM clips WHERE container = ?", [.text(key)])
                try run("DELETE FROM containers WHERE container = ?", [.text(key)])
            }
            for d in changes.deletes {
                try run("DELETE FROM clips WHERE container = ? AND id = ?",
                        [.text(d.container), .text(d.id.uuidString)])
            }
            for u in changes.upserts {
                try run("INSERT OR REPLACE INTO clips(container, id, data) VALUES(?, ?, ?)",
                        [.text(u.container), .text(u.id.uuidString), .blob(u.data)])
            }
            for c in changes.containers {
                try run("INSERT OR REPLACE INTO containers(container, ord, name, color, ids) VALUES(?, ?, ?, ?, ?)",
                        [.text(c.key), .int(c.order), c.name.map(Bind.text) ?? .null,
                         c.colorHex.map(Bind.text) ?? .null, .blob(Self.blob(from: c.ids))])
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Folds the WAL back into the main file so the database stays one file
    /// between launches.
    func checkpoint() {
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }

    // MARK: - SQLite plumbing

    private enum Bind {
        case text(String), blob(Data), int(Int), null
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw DBError.sql(msg)
        }
    }

    private var statements: [String: OpaquePointer] = [:]

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let stmt = statements[sql] {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            return stmt
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DBError.sql(String(cString: sqlite3_errmsg(db)))
        }
        statements[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ values: [Bind]) {
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, Self.transient)
            case .blob(let d):
                _ = d.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(raw.count), Self.transient)
                }
            case .int(let n): sqlite3_bind_int64(stmt, idx, Int64(n))
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    private func run(_ sql: String, _ values: [Bind]) throws {
        let stmt = try prepared(sql)
        bind(stmt, values)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.sql(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func query(_ sql: String, row: (OpaquePointer) -> Void) throws {
        let stmt = try prepared(sql)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt); continue }
            if rc == SQLITE_DONE { return }
            throw DBError.sql(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func scalarInt(_ sql: String) throws -> Int {
        var value = 0
        try query(sql) { value = Int(sqlite3_column_int64($0, 0)) }
        return value
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        guard let p = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: p)
    }

    private static func blob(_ stmt: OpaquePointer, _ col: Int32) -> Data {
        let n = Int(sqlite3_column_bytes(stmt, col))
        guard n > 0, let p = sqlite3_column_blob(stmt, col) else { return Data() }
        return Data(bytes: p, count: n)
    }

    static func blob(from ids: [UUID]) -> Data {
        var data = Data(capacity: ids.count * 16)
        for id in ids {
            withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func uuids(from data: Data) -> [UUID] {
        guard data.count % 16 == 0 else { return [] }
        var out: [UUID] = []
        out.reserveCapacity(data.count / 16)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                var t: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
                withUnsafeMutableBytes(of: &t) { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[offset..<offset + 16]))
                }
                out.append(UUID(uuid: t))
                offset += 16
            }
        }
        return out
    }
}

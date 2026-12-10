import Foundation

/// Reads and writes `ClipboardStore`'s history and pinboards.
///
/// Local stores live in `store.sqlite` (see `ClipDatabase`): a save diffs the
/// current clips against what was last written and sends only the changed
/// rows. The iCloud Drive mode keeps the shared `store.json`, because that
/// file is the sync channel between Macs. Encoding and disk writes run on a
/// serial background queue, so a capture never blocks the main thread on I/O.
@MainActor
final class ClipStorePersistence {
    struct Snapshot: Codable {
        var history: [ClipItem]
        var pinboards: [Pinboard]
    }

    /// The file a migrated `store.json` is renamed to. It is kept as a backup.
    static let migratedJSONName = "store.json.pre-sqlite"

    private let ioQueue = DispatchQueue(label: "com.greycorelabs.pesty.store-io", qos: .utility)
    private(set) var database: ClipDatabase?
    private var persistedItems: [String: [UUID: ClipItem]] = [:]
    private var persistedContainers: [String: ClipDatabase.ContainerRow] = [:]
    /// Set after a failed write or a mode switch: the next save rewrites everything.
    private var needsFullRewrite = false
    private let encoder = JSONEncoder()

    var usesDatabase: Bool { database != nil }

    init(base: URL, useDatabase: Bool) {
        if useDatabase { openDatabase(in: base) }
    }

    private func openDatabase(in base: URL) {
        database = try? ClipDatabase(url: base.appendingPathComponent("store.sqlite"))
        persistedItems = [:]
        persistedContainers = [:]
        needsFullRewrite = true
    }

    /// Switches between the local database and the iCloud Drive JSON file.
    func switchMode(base: URL, useDatabase: Bool) {
        flush()
        database = nil
        if useDatabase { openDatabase(in: base) }
    }

    /// Waits for queued writes to reach disk.
    func flush() {
        ioQueue.sync {}
    }

    /// Folds the write-ahead log into the database file, at quit.
    func checkpoint() {
        guard let db = database else { return }
        ioQueue.sync { db.checkpoint() }
    }

    // MARK: - Load

    func load(jsonURL: URL) -> Snapshot? {
        guard let db = database else { return Self.readJSON(jsonURL) }
        if db.isEmpty {
            // First launch with the database: import store.json once, keep it as a backup.
            guard let snap = Self.readJSON(jsonURL) else {
                needsFullRewrite = false
                return nil
            }
            if write(Snapshot(history: snap.history, pinboards: snap.pinboards), wait: true, replaceAll: true) {
                let backup = jsonURL.deletingLastPathComponent().appendingPathComponent(Self.migratedJSONName)
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.moveItem(at: jsonURL, to: backup)
            }
            return snap
        }
        let decoder = JSONDecoder()
        var items: [String: [UUID: ClipItem]] = [:]
        let containerRows: [ClipDatabase.ContainerRow]
        do {
            containerRows = try db.read { container, id, data in
                if let item = try? decoder.decode(ClipItem.self, from: data) {
                    items[container, default: [:]][id] = item
                }
            }
        } catch {
            return nil
        }
        func ordered(_ container: String, _ ids: [UUID]) -> [ClipItem] {
            guard var pool = items[container] else { return [] }
            var out: [ClipItem] = []
            out.reserveCapacity(pool.count)
            for id in ids { if let item = pool.removeValue(forKey: id) { out.append(item) } }
            // Rows the order list does not name (an interrupted write) keep date order.
            out.append(contentsOf: pool.values.sorted { $0.createdAt > $1.createdAt })
            return out
        }
        var history: [ClipItem] = []
        var pinboards: [Pinboard] = []
        for row in containerRows {
            if row.key == ClipDatabase.historyContainer {
                history = ordered(row.key, row.ids)
            } else if let id = UUID(uuidString: row.key) {
                pinboards.append(Pinboard(id: id, name: row.name ?? "",
                                          colorHex: row.colorHex ?? "#5B8DEF",
                                          items: ordered(row.key, row.ids)))
            }
        }
        persistedItems = items
        persistedContainers = Dictionary(containerRows.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        needsFullRewrite = false
        return Snapshot(history: history, pinboards: pinboards)
    }

    private static func readJSON(_ url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    // MARK: - Save

    /// Writes the store. Returns false only for a synchronous write that failed.
    @discardableResult
    func save(history: [ClipItem], pinboards: [Pinboard], jsonURL: URL, wait: Bool,
              onSaved: @escaping @MainActor () -> Void) -> Bool {
        let snap = Snapshot(history: history, pinboards: pinboards)
        guard database != nil else {
            writeJSON(snap, to: jsonURL, wait: wait, onSaved: onSaved)
            return true
        }
        let ok = write(snap, wait: wait, replaceAll: needsFullRewrite, onSaved: onSaved)
        return ok
    }

    private func writeJSON(_ snap: Snapshot, to url: URL, wait: Bool, onSaved: @escaping @MainActor () -> Void) {
        let work = {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        if wait {
            ioQueue.sync(execute: work)
            onSaved()
        } else {
            ioQueue.async {
                work()
                DispatchQueue.main.async { MainActor.assumeIsolated { onSaved() } }
            }
        }
    }

    /// Diffs `snap` against the last write and sends the difference to SQLite.
    @discardableResult
    private func write(_ snap: Snapshot, wait: Bool, replaceAll: Bool,
                       onSaved: (@MainActor () -> Void)? = nil) -> Bool {
        guard let db = database else { return false }
        var changes = ClipDatabase.Changes()
        changes.replaceAll = replaceAll
        let oldItems = replaceAll ? [:] : persistedItems
        let oldContainers = replaceAll ? [:] : persistedContainers
        var newItems: [String: [UUID: ClipItem]] = [:]
        var newContainers: [String: ClipDatabase.ContainerRow] = [:]

        func diff(_ key: String, _ items: [ClipItem], row: ClipDatabase.ContainerRow) {
            let old = oldItems[key] ?? [:]
            var current: [UUID: ClipItem] = [:]
            current.reserveCapacity(items.count)
            for item in items where current[item.id] == nil {
                current[item.id] = item
                if old[item.id] != item, let data = try? encoder.encode(item) {
                    changes.upserts.append((key, item.id, data))
                }
            }
            for id in old.keys where current[id] == nil {
                changes.deletes.append((key, id))
            }
            newItems[key] = current
            if oldContainers[key] != row { changes.containers.append(row) }
            newContainers[key] = row
        }

        diff(ClipDatabase.historyContainer, snap.history,
             row: .init(key: ClipDatabase.historyContainer, order: -1, name: nil, colorHex: nil,
                        ids: snap.history.map(\.id)))
        for (index, board) in snap.pinboards.enumerated() {
            let key = board.id.uuidString
            diff(key, board.items,
                 row: .init(key: key, order: index, name: board.name, colorHex: board.colorHex,
                            ids: board.items.map(\.id)))
        }
        for key in oldContainers.keys where newContainers[key] == nil {
            changes.removedContainers.append(key)
            changes.deletes.removeAll { $0.container == key }
        }

        persistedItems = newItems
        persistedContainers = newContainers
        needsFullRewrite = false
        guard !changes.isEmpty else {
            onSaved?()
            return true
        }

        if wait {
            var failed = false
            ioQueue.sync {
                do { try db.apply(changes) } catch { failed = true }
            }
            if failed { needsFullRewrite = true }
            onSaved?()
            return !failed
        }
        ioQueue.async { [weak self] in
            var failed = false
            do { try db.apply(changes) } catch { failed = true }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if failed { self?.needsFullRewrite = true }
                    onSaved?()
                }
            }
        }
        return true
    }
}

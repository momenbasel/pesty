import Foundation
import SwiftData

@Model
final class StoredBoard {
    var boardID: UUID
    var name: String
    var colorHex: String
    var ordinal: Int

    init(_ board: Pinboard, ordinal: Int) {
        boardID = board.id
        name = board.name
        colorHex = board.colorHex
        self.ordinal = ordinal
    }
}

@Model
final class StoredClip {
    var clipID: UUID
    var boardID: UUID?
    var ordinal: Int
    var kind: String
    var text: String?
    var rtfData: Data?
    var htmlData: Data?
    var imageFileName: String?
    var imageHash: String?
    var fileURLs: [String]
    var colorHex: String?
    var sourceBundleID: String?
    var sourceAppName: String?
    var customTitle: String?
    var createdAt: Date

    init(_ clip: ClipItem, boardID: UUID?, ordinal: Int) {
        self.boardID = boardID
        self.ordinal = ordinal
        clipID = clip.id
        kind = clip.type.rawValue
        text = clip.text
        rtfData = clip.rtfData
        htmlData = clip.htmlData
        imageFileName = clip.imageFileName
        imageHash = clip.imageHash
        fileURLs = clip.fileURLs
        colorHex = clip.colorHex
        sourceBundleID = clip.sourceBundleID
        sourceAppName = clip.sourceAppName
        customTitle = clip.customTitle
        createdAt = clip.createdAt
    }

    func item() throws -> ClipItem {
        guard let type = ClipType(rawValue: kind) else { throw SwiftDataStore.Failure.invalidClip }
        return ClipItem(id: clipID, type: type, text: text, rtfData: rtfData, htmlData: htmlData,
                        imageFileName: imageFileName, imageHash: imageHash, fileURLs: fileURLs,
                        colorHex: colorHex, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName,
                        customTitle: customTitle, createdAt: createdAt)
    }
}

/// Committed with the first snapshot, including an intentionally empty library.
@Model
final class LibraryState {
    var imported: Bool
    init() { imported = true }
}

@Model
final class SyncMetadata {
    var key: String
    var value: Data

    init(key: String, value: Data) {
        self.key = key
        self.value = value
    }
}

/// One context per open library. The UI already holds the full snapshot;
/// retain the corresponding rows so subsequent saves require no fetch.
final class SwiftDataStore {
    struct Snapshot: Codable, Equatable {
        var history: [ClipItem]
        var pinboards: [Pinboard]
    }

    enum Failure: Error { case invalidClip, missingBoard, migrationMismatch, invalidImage }

    private let base: URL
    private let context: ModelContext
    private var clips: [StoredClip] = []
    private var boards: [StoredBoard] = []
    private var initialized = false
    private(set) var snapshot = Snapshot(history: [], pinboards: [])

    init(url: URL, previousDrive: URL? = nil) throws {
        let config = ModelConfiguration(url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: StoredBoard.self, StoredClip.self, LibraryState.self,
                                           SyncMetadata.self, configurations: config)
        context = ModelContext(container)
        context.autosaveEnabled = false
        let fm = FileManager.default
        base = url.deletingLastPathComponent()
        initialized = try context.fetchCount(FetchDescriptor<LibraryState>()) > 0
        if initialized {
            try reload()
            if previousDrive == nil { return }
            if try metadata("drive-imported") != nil { return }
        }

        // Import the active Drive library once. A shared file may still be
        // used by other Macs, so only a local import is eligible for removal.
        let source = (previousDrive ?? base).appendingPathComponent("store.json")
        if previousDrive == nil && !fm.fileExists(atPath: source.path) { return }
        let data = try Data(contentsOf: source)
        var imported = try JSONDecoder().decode(Snapshot.self, from: data)
        if let previousDrive {
            try Self.copyImages(imported, from: previousDrive, to: base)
            // Drive was the active library. Keep its edits and ordering while
            // preserving entries found only in the previous local database.
            if initialized {
                let ids = Set(imported.history.map(\.id))
                imported.history += snapshot.history.filter { !ids.contains($0.id) }
                imported.history.sort { $0.createdAt > $1.createdAt }
                for board in snapshot.pinboards {
                    if let index = imported.pinboards.firstIndex(where: { $0.id == board.id }) {
                        let pinned = Set(imported.pinboards[index].items.map(\.id))
                        imported.pinboards[index].items += board.items.filter { !pinned.contains($0.id) }
                    } else {
                        imported.pinboards.append(board)
                    }
                }
            }
        }
        try save(imported)
        let reader = ModelContext(container)
        guard try Self.fetch(reader).snapshot == imported else { throw Failure.migrationMismatch }
        if previousDrive != nil { try setMetadata(Data([1]), for: "drive-imported") }
        if previousDrive == nil, (try? Data(contentsOf: source)) == data {
            try? fm.removeItem(at: source)
        }
    }

    private static func copyImages(_ value: Snapshot, from source: URL, to base: URL) throws {
        let fm = FileManager.default
        let folder = base.appendingPathComponent("images")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in Set((value.history + value.pinboards.flatMap(\.items)).compactMap(\.imageFileName)) {
            guard name == (name as NSString).lastPathComponent, name.hasSuffix(".png") else {
                throw Failure.invalidImage
            }
            let src = source.appendingPathComponent("images").appendingPathComponent(name)
            let dst = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) {
                guard fm.contentsEqual(atPath: src.path, andPath: dst.path) else { throw Failure.invalidImage }
            } else {
                try fm.copyItem(at: src, to: dst)
            }
        }
    }

    private static func fetch(_ context: ModelContext) throws -> (snapshot: Snapshot, boards: [StoredBoard], clips: [StoredClip]) {
        let boards = try context.fetch(FetchDescriptor<StoredBoard>(sortBy: [SortDescriptor(\.ordinal)]))
        let clips = try context.fetch(FetchDescriptor<StoredClip>(sortBy: [SortDescriptor(\.ordinal)]))
        var groups = [UUID?: [ClipItem]]()
        for row in clips { groups[row.boardID, default: []].append(try row.item()) }
        let history = groups.removeValue(forKey: nil) ?? []
        let pinboards = boards.map {
            Pinboard(id: $0.boardID, name: $0.name, colorHex: $0.colorHex,
                     items: groups.removeValue(forKey: $0.boardID) ?? [])
        }
        guard groups.isEmpty else { throw Failure.missingBoard }
        return (Snapshot(history: history, pinboards: pinboards), boards, clips)
    }

    private func reload() throws {
        (snapshot, boards, clips) = try Self.fetch(context)
    }

    private struct Key: Hashable {
        let board: UUID?
        let clip: UUID
    }

    func save(_ value: Snapshot) throws {
        if initialized && value == snapshot { return }
        defer { if context.hasChanges { context.rollback() } }
        if !initialized { context.insert(LibraryState()) }
        var pending = Dictionary(grouping: clips) { Key(board: $0.boardID, clip: $0.clipID) }
        var nextClips: [StoredClip] = []
        func sync(_ items: [ClipItem], board: UUID?) throws {
            // History grows at the front. Number from the tail so a new
            // capture normally inserts just one row.
            let offset = board == nil ? -items.count : 0
            for (index, item) in items.enumerated() {
                let key = Key(board: board, clip: item.id)
                let position = offset + index
                if let old = pending[key]?.popLast() {
                    if try old.item() == item {
                        if old.ordinal != position { old.ordinal = position }
                        nextClips.append(old)
                        continue
                    }
                    context.delete(old)
                }
                let row = StoredClip(item, boardID: board, ordinal: position)
                context.insert(row)
                nextClips.append(row)
            }
        }
        try sync(value.history, board: nil)
        var remaining = Dictionary(grouping: boards, by: \.boardID)
        var nextBoards: [StoredBoard] = []
        for (index, board) in value.pinboards.enumerated() {
            if let old = remaining[board.id]?.popLast() {
                if old.ordinal != index { old.ordinal = index }
                if old.name != board.name { old.name = board.name }
                if old.colorHex != board.colorHex { old.colorHex = board.colorHex }
                nextBoards.append(old)
            } else {
                let row = StoredBoard(board, ordinal: index)
                context.insert(row)
                nextBoards.append(row)
            }
            try sync(board.items, board: board.id)
        }
        for row in pending.values.joined() { context.delete(row) }
        for row in remaining.values.joined() { context.delete(row) }
        try context.save()
        initialized = true
        snapshot = value
        clips = nextClips
        boards = nextBoards
    }

    private func metadata(_ key: String) throws -> SyncMetadata? {
        try context.fetch(FetchDescriptor<SyncMetadata>(predicate: #Predicate { $0.key == key })).first
    }

    func setMetadata(_ data: Data?, for key: String) throws {
        defer { if context.hasChanges { context.rollback() } }
        if let row = try metadata(key) {
            if let data { row.value = data } else { context.delete(row) }
        } else if let data {
            context.insert(SyncMetadata(key: key, value: data))
        }
        try context.save()
    }

    func syncValue<T: Codable>(_ type: T.Type, key: String) throws -> T? {
        if let row = try metadata(key) {
            return try PropertyListDecoder().decode(type, from: row.value)
        }
        let source = base.appendingPathComponent(key + ".json")
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let bytes = try Data(contentsOf: source)
        let value = try JSONDecoder().decode(type, from: bytes)
        let encoded = try PropertyListEncoder().encode(value)
        try setMetadata(encoded, for: key)
        if try metadata(key)?.value == encoded, (try? Data(contentsOf: source)) == bytes {
            try? FileManager.default.removeItem(at: source)
        }
        return value
    }

    func recordFields(_ name: String) throws -> Data? {
        try metadata("record:" + name)?.value
    }

    func clearRecordFields() throws {
        defer { if context.hasChanges { context.rollback() } }
        for row in try context.fetch(FetchDescriptor<SyncMetadata>()) where row.key.hasPrefix("record:") {
            context.delete(row)
        }
        try context.save()
    }
}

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

enum SwiftDataStore {
    struct Snapshot: Codable, Equatable {
        var history: [ClipItem]
        var pinboards: [Pinboard]
    }

    enum Failure: Error { case invalidClip, missingBoard }

    private static func context(_ url: URL) throws -> ModelContext {
        let config = ModelConfiguration(url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: StoredBoard.self, StoredClip.self, LibraryState.self,
                                           configurations: config)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    static func read(_ url: URL) throws -> Snapshot? {
        let fm = FileManager.default
        if url.pathExtension == "json" {
            guard fm.fileExists(atPath: url.path) else { return nil }
            return try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
        }
        let context = try context(url)
        if try context.fetchCount(FetchDescriptor<LibraryState>()) == 0 {
            let base = url.deletingLastPathComponent()
            let legacy = base.appendingPathComponent("store.sqlite")
            let snapshot = try fm.fileExists(atPath: legacy.path)
                ? LegacySQLite.read(legacy) : read(base.appendingPathComponent("store.json"))
            guard let snapshot else { return nil }
            try write(snapshot, in: context)
            return snapshot
        }
        let boards = try context.fetch(FetchDescriptor<StoredBoard>(sortBy: [SortDescriptor(\.ordinal)]))
        var groups = [UUID?: [ClipItem]]()
        for row in try context.fetch(FetchDescriptor<StoredClip>(sortBy: [SortDescriptor(\.ordinal)])) {
            groups[row.boardID, default: []].append(try row.item())
        }
        let history = groups.removeValue(forKey: nil) ?? []
        let pinboards = boards.map {
            Pinboard(id: $0.boardID, name: $0.name, colorHex: $0.colorHex,
                     items: groups.removeValue(forKey: $0.boardID) ?? [])
        }
        guard groups.isEmpty else { throw Failure.missingBoard }
        return Snapshot(history: history, pinboards: pinboards)
    }

    static func save(_ snapshot: Snapshot, to url: URL) throws {
        if url.pathExtension == "json" {
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        try write(snapshot, in: context(url))
    }

    private struct Key: Hashable {
        let board: UUID?
        let clip: UUID
    }

    private static func write(_ snapshot: Snapshot, in context: ModelContext) throws {
        if try context.fetchCount(FetchDescriptor<LibraryState>()) == 0 { context.insert(LibraryState()) }
        var clips = Dictionary(grouping: try context.fetch(FetchDescriptor<StoredClip>())) {
            Key(board: $0.boardID, clip: $0.clipID)
        }
        func sync(_ items: [ClipItem], board: UUID?) throws {
            for (index, item) in items.enumerated() {
                let key = Key(board: board, clip: item.id)
                if let old = clips[key]?.popLast() {
                    if try old.item() == item {
                        if old.ordinal != index { old.ordinal = index }
                        continue
                    }
                    context.delete(old)
                }
                context.insert(StoredClip(item, boardID: board, ordinal: index))
            }
        }
        try sync(snapshot.history, board: nil)
        var boards = Dictionary(grouping: try context.fetch(FetchDescriptor<StoredBoard>()), by: \.boardID)
        for (index, board) in snapshot.pinboards.enumerated() {
            if let old = boards[board.id]?.popLast() {
                if old.ordinal != index { old.ordinal = index }
                if old.name != board.name { old.name = board.name }
                if old.colorHex != board.colorHex { old.colorHex = board.colorHex }
            } else {
                context.insert(StoredBoard(board, ordinal: index))
            }
            try sync(board.items, board: board.id)
        }
        for row in clips.values.joined() { context.delete(row) }
        for row in boards.values.joined() { context.delete(row) }
        try context.save()
    }
}

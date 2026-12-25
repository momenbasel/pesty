import AppKit
import Observation

extension Notification.Name {
    static let pestyStoreDidSave = Notification.Name("PestyStoreDidSave")
}

enum BarSource: Equatable {
    case history
    case pinboard(UUID)
}

enum CollectionDeletionResult {
    case cancelled
    case changed
    case removed
}

/// Whether keyboard focus currently belongs to the native search field or
/// to the clip strip. Lets the key monitor and the search field agree on
/// who owns a given keystroke without probing AppKit's first-responder
/// chain from every call site.
enum BarInputMode: Equatable {
    case cards
    case search
}

@Observable
@MainActor
final class ClipboardStore {
    static let shared = ClipboardStore()

    private(set) var history: [ClipItem] = [] { didSet { contentVersion &+= 1 } }
    private(set) var pinboards: [Pinboard] = [] { didSet { contentVersion &+= 1 } }

    /// Bumped on every history or pinboard change; keys the visible-items cache.
    @ObservationIgnored private var contentVersion = 0
    @ObservationIgnored private let searchIndex = ClipSearchIndex()
    @ObservationIgnored private var visibleCache: (key: VisibleKey, items: [ClipItem])?
    @ObservationIgnored private var typeCountsCache: (source: BarSource, version: Int, counts: [ClipType: Int])?
    @ObservationIgnored private var persistence: ClipStorePersistence!

    private struct VisibleKey: Equatable {
        var source: BarSource
        var type: ClipType?
        var query: String
        var version: Int
    }

    private var undoStack = ClipUndoStack()
    /// True while a deletion can still be undone; drives the bar's Undo button.
    private(set) var hasUndoableDeletion = false
    private var undoExpirationWorkItem: DispatchWorkItem?

    var source: BarSource = .history {
        didSet { if source != oldValue { clearMultiSelection() } }
    }
    var barInputMode: BarInputMode = .cards
    var searchText: String = "" {
        didSet { if searchText != oldValue { clearMultiSelection() } }
    }
    /// The content-type narrowing applied on top of the current source, or nil
    /// for every type. Like the search query it lives for one presentation of
    /// the bar: opening the strip always starts unfiltered.
    var typeFilter: ClipType? {
        didSet {
            guard typeFilter != oldValue else { return }
            clearMultiSelection()
            selectFirst()
        }
    }
    var selectedID: UUID? {
        willSet { selectionIsPointerDriven = false }
    }
    /// Mouse selection must leave the card under the pointer for a second
    /// click. Keyboard and programmatic selection still reposition the strip.
    private(set) var selectionIsPointerDriven = false
    private(set) var multiSelectedIDs: Set<UUID> = []
    private var selectionAnchorID: UUID?

    /// Bumped every time the bar is about to present. The hosting view is
    /// built once and cached, so the strip keeps its scroll offset across
    /// hide/show; selection alone cannot reset it because the newest clip is
    /// usually already selected and `onChange` never fires for equal values.
    private(set) var barPresentationToken = 0

    var historyLimit: Int {
        get { Settings.shared.historyLimit }
        set { Settings.shared.historyLimit = newValue; trimHistory() }
    }

    private var storeURL: URL
    private var imagesDir: URL
    private var baseDir: URL
    private var saveWorkItem: DispatchWorkItem?

    private var fileWatch: DispatchSourceFileSystemObject?
    private var ignoreWatchUntil: Date = .distantPast

    static var localBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pesty", isDirectory: true)
    }

    static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    static var iCloudBase: URL? {
        guard !isSandboxed else { return nil }
        let p = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: p.path) else { return nil }
        return p.appendingPathComponent("Pesty", isDirectory: true)
    }

    var iCloudAvailable: Bool { ClipboardStore.iCloudBase != nil }

    /// The on-disk store root (history JSON plus saved images), exposed so
    /// Settings can report how much space history actually uses.
    var dataDirectory: URL { baseDir }

    init(baseDirectory: URL? = nil) {
        let base = baseDirectory
            ?? (Settings.shared.iCloudSync ? ClipboardStore.iCloudBase : nil)
            ?? ClipboardStore.localBase
        baseDir = base
        imagesDir = base.appendingPathComponent("images", isDirectory: true)
        storeURL = base.appendingPathComponent("store.json")
        let usesICloudDrive = baseDirectory == nil && Settings.shared.iCloudSync
            && ClipboardStore.iCloudBase != nil
        prepareDirectories()
        persistence = ClipStorePersistence(base: base, useDatabase: !usesICloudDrive)
        load()
        if baseDirectory == nil && Settings.shared.iCloudSync { startWatching() }
    }

    private func prepareDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDir.path)
    }

    /// The clips of the collection currently on screen, before any narrowing.
    var sourceItems: [ClipItem] {
        switch source {
        case .history:
            return history
        case .pinboard(let id):
            return pinboards.first(where: { $0.id == id })?.items ?? []
        }
    }

    /// How many clips of each content type the current collection holds. The
    /// filter chips use this to stay off types that have nothing to show.
    var typeCounts: [ClipType: Int] {
        let items = sourceItems
        if let cached = typeCountsCache, cached.source == source, cached.version == contentVersion {
            return cached.counts
        }
        let counts = ClipFilter.typeCounts(in: items)
        typeCountsCache = (source, contentVersion, counts)
        return counts
    }

    /// Types present in the current collection, in canonical order.
    var availableTypes: [ClipType] {
        let counts = typeCounts
        return ClipType.allCases.filter { counts[$0, default: 0] > 0 }
    }

    /// The strip's clips. Views read this several times per render and every
    /// arrow key reads it again, so the filtered list is cached until the
    /// source, filter, query or content changes.
    var visibleItems: [ClipItem] {
        let items = sourceItems
        guard typeFilter != nil || !searchText.isEmpty else { return items }
        let key = VisibleKey(source: source, type: typeFilter, query: searchText, version: contentVersion)
        if let cached = visibleCache, cached.key == key { return cached.items }
        // Typing one more character can only narrow the matches, so search the
        // previous result instead of the whole collection.
        var pool = items
        searchIndex.prune(toFit: history + pinboards.flatMap(\.items))
        if let cached = visibleCache, cached.key.source == key.source, cached.key.type == key.type,
           cached.key.version == key.version,
           !cached.key.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           key.query.hasPrefix(cached.key.query) {
            pool = cached.items
        }
        let result = ClipFilter.applying(type: typeFilter, searchText: searchText, to: pool, index: searchIndex)
        visibleCache = (key, result)
        return result
    }

    var selectedItem: ClipItem? {
        guard let id = selectedID else { return nil }
        return visibleItems.first(where: { $0.id == id })
    }

    /// Whether a captured clip should take the selection.
    ///
    /// The newest clip takes it only while the strip shows unfiltered history:
    /// under an active filter or query the new clip may not be visible, and
    /// selecting an invisible card would strand Return and the arrow keys on a
    /// clip the user cannot see.
    ///
    /// The exception is a narrowed list that has no valid selection left. A
    /// capture that matches the narrowing has just repopulated the strip, and
    /// leaving nothing selected would make Return and Command-C silent no-ops
    /// on cards the user can see.
    private func selectsCaptured(_ item: ClipItem) -> Bool {
        guard source == .history, multiSelectedIDs.isEmpty else { return false }
        if searchText.isEmpty && typeFilter == nil { return true }
        let hasVisibleSelection = selectedID.map { id in
            visibleItems.contains { $0.id == id }
        } ?? false
        return !hasVisibleSelection && visibleItems.contains { $0.id == item.id }
    }

    func addCaptured(_ item: ClipItem) {
        if let idx = history.firstIndex(where: { $0.sameContent(as: item) }) {
            if item.imageFileName != history[idx].imageFileName { deleteImageFile(item) }
            var existing = history.remove(at: idx)
            existing.createdAt = item.createdAt
            history.insert(existing, at: 0)
            if selectsCaptured(existing) {
                selectedID = existing.id
                selectionAnchorID = existing.id
            }
            scheduleSave()
            return
        }
        history.insert(item, at: 0)
        trimHistory()
        if selectsCaptured(item) {
            selectedID = item.id
            selectionAnchorID = item.id
        }
        scheduleSave()
    }

    /// A Copy from the Paste Bar is an intentional use of an existing clip.
    /// Promote it explicitly because the clipboard monitor correctly ignores
    /// Pesty's own pasteboard writes, so a plain re-copy would otherwise leave
    /// the clip sitting wherever it already was in history.
    func promoteCopiedItem(_ item: ClipItem, at date: Date = .now) {
        if history.contains(where: { $0.sameContent(as: item) }) {
            var copied = item
            copied.createdAt = date
            addCaptured(copied)
            return
        }
        // A Pinboard card with no history twin: history gets its own copy, as
        // it would from any other app's copy, never the pinboard's UUID.
        addCaptured(independentCopy(of: item, createdAt: date))
    }

    /// Promotes a multi-clip paste or copy as a block: the clips end up at the
    /// front of history in the order they were given.
    func promoteCopiedItems(_ items: [ClipItem], at date: Date = .now) {
        for (offset, item) in items.reversed().enumerated() {
            promoteCopiedItem(item, at: date.addingTimeInterval(Double(offset) * 0.001))
        }
    }

    func applyRetentionPolicy() { trimHistory(); scheduleSave() }

    func retentionRemovalCount(mode: HistoryRetentionMode, limit: Int, days: Int) -> Int {
        switch mode {
        case .itemCount:
            return max(0, history.count - max(20, limit))
        case .timeInterval:
            // days == 0 means "forever" - no age-based cutoff, just the safety cap.
            guard let cutoff = Self.retentionCutoff(daysAgo: days) else {
                return max(0, history.count - Self.timeRetentionSafetyCap)
            }
            let byAge = history.filter { $0.createdAt < cutoff }.count
            return byAge + max(0, (history.count - byAge) - Self.timeRetentionSafetyCap)
        }
    }

    private static let timeRetentionSafetyCap = 5000

    private static func retentionCutoff(daysAgo days: Int) -> Date? {
        guard days > 0 else { return nil }
        return Date().addingTimeInterval(-TimeInterval(days) * 86_400)
    }

    private(set) var retentionPrunedRecordNames: Set<String> = []

    func isRetentionPruned(_ recordName: String) -> Bool {
        retentionPrunedRecordNames.contains(recordName)
    }

    private func trimHistory() {
        var removed: [ClipItem] = []
        switch Settings.shared.historyRetentionMode {
        case .itemCount:
            if history.count > historyLimit {
                removed = Array(history[historyLimit...])
                history.removeLast(history.count - historyLimit)
            }
        case .timeInterval:
            // days == 0 means "forever" - skip the age cutoff, keep the safety cap.
            if let cutoff = Self.retentionCutoff(daysAgo: Settings.shared.historyRetentionDays) {
                let old = history.filter { $0.createdAt < cutoff }
                if !old.isEmpty {
                    removed += old
                    history.removeAll { $0.createdAt < cutoff }
                }
            }
            if history.count > Self.timeRetentionSafetyCap {
                removed += Array(history[Self.timeRetentionSafetyCap...])
                history.removeLast(history.count - Self.timeRetentionSafetyCap)
            }
        }
        guard !removed.isEmpty else { return }
        for item in removed { deleteImageFile(item) }
        markRetentionPruned(removed)
        reconcileMultiSelection()
        if let sel = selectedID, removed.contains(where: { $0.id == sel }) { selectFirst() }
    }

    private func markRetentionPruned(_ items: [ClipItem]) {
        let names = items.map { $0.id.uuidString }
        retentionPrunedRecordNames.formUnion(names)
        #if MAS
        CloudSyncService.shared.retainRemoteRecords(named: names)
        #endif
    }

    /// Deletes a clip from the collection currently on screen only. A Pinboard
    /// is an independently saved collection: deleting a card from history must
    /// not erase saved copies, and deleting a pinboard copy must not touch
    /// history or other pinboards, even for legacy clips that share an id.
    /// Deleting exactly what was removed also closes an image-file leak: the
    /// old cross-container removal deleted entries under two file names but
    /// cleaned up only one of them.
    func delete(_ item: ClipItem, permanently: Bool = false) {
        delete(items: [item], permanently: permanently)
    }

    /// A deletion stays undoable for five minutes unless `permanently` is
    /// set for this one (Option was held) or the setting says so for all.
    func delete(items: [ClipItem], permanently: Bool = false) {
        let ids = Set(items.map(\.id))
        guard !ids.isEmpty else { return }
        // Captured before removal so repeated deletes walk down the list
        // instead of snapping back to the newest clip every time.
        let deletedIndex = visibleItems.firstIndex(where: { ids.contains($0.id) })
        let selectionDeleted = selectedID.map { ids.contains($0) } ?? false
        let placements: [ClipPlacement]
        switch source {
        case .history:
            placements = Self.placements(of: ids, in: history, container: .history)
            history.removeAll { ids.contains($0.id) }
        case .pinboard(let boardID):
            guard let boardIndex = pinboards.firstIndex(where: { $0.id == boardID }) else { return }
            placements = Self.placements(of: ids, in: pinboards[boardIndex].items, container: source)
            pinboards[boardIndex].items.removeAll { ids.contains($0.id) }
        }
        if permanently || Settings.shared.deletePermanently {
            for placement in placements { deleteImageFile(placement.item) }
        } else {
            undoStack.push(placements, at: Date())
            refreshUndoState()
        }
        multiSelectedIDs.subtract(ids)
        if multiSelectedIDs.count <= 1 { multiSelectedIDs = [] }
        if selectionDeleted {
            let remaining = visibleItems
            if let index = deletedIndex, !remaining.isEmpty {
                selectedID = remaining[min(index, remaining.count - 1)].id
            } else {
                selectFirst()
            }
            selectionAnchorID = selectedID
        }
        reconcileMultiSelection()
        scheduleSave()
    }

    func clearHistory(confirm: (Int, Bool) -> Bool) -> CollectionDeletionResult {
        let old = history
        let pendingUndo = hasUndoableDeletion
        guard !old.isEmpty || pendingUndo, confirm(old.count, pendingUndo) else { return .cancelled }
        guard history == old, pendingUndo || !hasUndoableDeletion else { return .changed }
        history.removeAll()
        if source == .history { selectedID = nil }
        forgetDeletions()
        for item in old { deleteImageFile(item) }
        reconcileMultiSelection()
        scheduleSave()
        return .removed
    }

    private static func placements(of ids: Set<UUID>, in items: [ClipItem],
                                   container: BarSource) -> [ClipPlacement] {
        items.indices.compactMap { index in
            guard ids.contains(items[index].id) else { return nil }
            return ClipPlacement(container: container,
                                 index: index,
                                 item: items[index],
                                 predecessorID: index > 0 ? items[index - 1].id : nil,
                                 successorID: index + 1 < items.count ? items[index + 1].id : nil)
        }
    }

    /// Puts the newest deletion back where it was, every clip of a bulk
    /// delete at once, while its five-minute window is open.
    @discardableResult
    func undoLastDelete() -> Bool {
        refreshUndoState()
        guard let deletion = undoStack.pop(at: Date()) else { return false }
        var restored: [UUID] = []
        for placement in deletion.placements.sorted(by: { $0.index < $1.index }) {
            switch placement.container {
            case .history:
                if restore(placement, into: &history) { restored.append(placement.item.id) }
            case .pinboard(let boardID):
                guard let i = pinboards.firstIndex(where: { $0.id == boardID }) else {
                    deleteImageFile(placement.item)
                    continue
                }
                if restore(placement, into: &pinboards[i].items) { restored.append(placement.item.id) }
            }
        }
        refreshUndoState()
        if let id = restored.first(where: { id in visibleItems.contains(where: { $0.id == id }) }) {
            selectedID = id
            selectionAnchorID = id
        }
        reconcileMultiSelection()
        scheduleSave()
        return true
    }

    /// A clip that came back by other means in the meantime (copied again,
    /// or synced in) is left as it is rather than doubled.
    private func restore(_ placement: ClipPlacement, into items: inout [ClipItem]) -> Bool {
        let item = placement.item
        if items.contains(where: { $0.id == item.id || $0.sameContent(as: item) }) {
            deleteImageFile(item)
            return false
        }
        items.insert(item, at: placement.restorationIndex(in: items))
        return true
    }

    /// Drops deletions whose window has closed, releasing the image files
    /// they kept, and arms a timer for the next one so the Undo button
    /// retires on time.
    private func refreshUndoState() {
        let now = Date()
        for deletion in undoStack.removeExpired(at: now) {
            for placement in deletion.placements { deleteImageFile(placement.item) }
        }
        hasUndoableDeletion = !undoStack.isEmpty
        undoExpirationWorkItem?.cancel()
        undoExpirationWorkItem = nil
        guard let expiration = undoStack.nextExpiration else { return }
        let work = DispatchWorkItem { [weak self] in self?.refreshUndoState() }
        undoExpirationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiration.timeIntervalSince(now)),
                                      execute: work)
    }

    /// Clear History and removing a Pinboard are the moments deleted content
    /// is expected to be gone for good, so nothing stays restorable. Quitting
    /// forgets as well, since the stack does not outlive the process and the
    /// image files it kept would otherwise be orphaned.
    func forgetDeletions() {
        for deletion in undoStack.removeAll() {
            for placement in deletion.placements { deleteImageFile(placement.item) }
        }
        refreshUndoState()
    }

    @discardableResult
    func addPinboard(name: String, colorHex: String? = nil) -> Pinboard {
        let b = Pinboard(name: name, colorHex: colorHex ?? PinboardColor.suggested(for: pinboards).rawValue)
        pinboards.append(b)
        scheduleSave()
        return b
    }

    func renamePinboard(_ id: UUID, to name: String) {
        guard let i = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[i].name = name
        scheduleSave()
    }

    func setPinboardColor(_ id: UUID, to color: PinboardColor) {
        guard let i = pinboards.firstIndex(where: { $0.id == id }),
              pinboards[i].colorHex != color.rawValue else { return }
        pinboards[i].colorHex = color.rawValue
        scheduleSave()
    }

    func deletePinboard(_ id: UUID, confirm: (Pinboard, Bool) -> Bool) -> CollectionDeletionResult {
        let pendingUndo = hasUndoableDeletion
        guard let board = pinboards.first(where: { $0.id == id }),
              confirm(board, pendingUndo) else { return .cancelled }
        guard let i = pinboards.firstIndex(of: board), pendingUndo || !hasUndoableDeletion else { return .changed }
        if source == .pinboard(id) {
            source = .history
            selectFirst()
        }
        let removedItems = pinboards[i].items
        pinboards.remove(at: i)
        forgetDeletions()
        for item in removedItems { deleteImageFile(item) }
        reconcileMultiSelection()
        scheduleSave()
        return .removed
    }

    func saveToPinboard(_ item: ClipItem, boardID: UUID) {
        guard let i = pinboards.firstIndex(where: { $0.id == boardID }) else { return }
        if pinboards[i].items.contains(where: { $0.sameContent(as: item) }) { return }
        pinboards[i].items.insert(independentCopy(of: item, createdAt: item.createdAt), at: 0)
        scheduleSave()
    }

    /// A copy with its own UUID and its own image file, so no two containers
    /// ever share an identity (one sync record per container) or a file.
    private func independentCopy(of item: ClipItem, createdAt: Date) -> ClipItem {
        var copy = ClipItem(
            type: item.type,
            text: item.text,
            rtfData: item.rtfData,
            htmlData: item.htmlData,
            imageFileName: item.imageFileName,
            imageHash: item.imageHash,
            fileURLs: item.fileURLs,
            colorHex: item.colorHex,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            customTitle: item.customTitle,
            createdAt: createdAt)
        if let dup = duplicateImageFile(item) { copy.imageFileName = dup }
        return copy
    }

    func item(withID id: UUID) -> ClipItem? {
        if let item = history.first(where: { $0.id == id }) { return item }
        return pinboards.lazy.flatMap(\.items).first(where: { $0.id == id })
    }

    @discardableResult
    func updateTextContent(_ text: String, richTextData: Data? = nil, for item: ClipItem) -> Bool {
        guard [.text, .richText, .link].contains(item.type),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let type: ClipType = richTextData != nil ? .richText : (isWebLink(text) ? .link : .text)
        return updateContent(of: item) { existing in
            var updated = existing
            updated.type = type
            updated.text = text
            updated.rtfData = richTextData
            updated.htmlData = nil
            updated.colorHex = nil
            return updated
        }
    }

    @discardableResult
    func updateColorContent(_ hex: String, for item: ClipItem) -> Bool {
        guard item.type == .color, let color = NSColor(hex: hex) else { return false }
        let normalized = color.hexString
        return updateContent(of: item) { existing in
            var updated = existing
            updated.type = .color
            updated.text = nil
            updated.rtfData = nil
            updated.htmlData = nil
            updated.colorHex = normalized
            return updated
        }
    }

    private func updateContent(of item: ClipItem, transform: (ClipItem) -> ClipItem) -> Bool {
        var changed = false
        let now = Date()

        if let i = history.firstIndex(where: { $0.id == item.id }) {
            var updated = transform(history[i])
            if updated != history[i] {
                updated.createdAt = now
                history.remove(at: i)
                removeContentDuplicates(of: updated, in: &history)
                history.insert(updated, at: 0)
                changed = true
            }
        }

        for b in pinboards.indices {
            guard let i = pinboards[b].items.firstIndex(where: { $0.id == item.id }) else { continue }
            var updated = transform(pinboards[b].items[i])
            if updated != pinboards[b].items[i] {
                updated.createdAt = now
                pinboards[b].items[i] = updated
                removeContentDuplicates(of: updated, in: &pinboards[b].items)
                changed = true
            }
        }

        guard changed else { return false }
        retentionPrunedRecordNames.remove(item.id.uuidString)
        if selectedItem == nil { selectFirst() }
        reconcileMultiSelection()
        scheduleSave()
        return true
    }

    private func removeContentDuplicates(of item: ClipItem, in items: inout [ClipItem]) {
        let key = contentKey(item)
        let duplicates = items.filter { $0.id != item.id && contentKey($0) == key }
        guard !duplicates.isEmpty else { return }
        items.removeAll { $0.id != item.id && contentKey($0) == key }
        for duplicate in duplicates { deleteImageFile(duplicate) }
    }

    private func isWebLink(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(" "), !value.contains("\n"),
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return false }
        return true
    }

    func setTitle(_ title: String, for item: ClipItem) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        if let i = history.firstIndex(where: { $0.id == item.id }) { history[i].customTitle = value }
        for b in pinboards.indices {
            if let i = pinboards[b].items.firstIndex(where: { $0.id == item.id }) {
                pinboards[b].items[i].customTitle = value
            }
        }
        reconcileMultiSelection()
        if selectedItem == nil { selectFirst() }
        scheduleSave()
    }

    /// Also resets the anchor: a range extended after the selection jumped to
    /// the first clip must start there, not wherever the anchor was left.
    func selectFirst() {
        selectedID = visibleItems.first?.id
        selectionAnchorID = selectedID
    }

    /// Advances the content-type filter from the keyboard (⌘⇧F): All, then
    /// each type the current collection actually holds, then All again.
    func cycleTypeFilter() {
        typeFilter = ClipFilter.nextTypeFilter(after: typeFilter, available: availableTypes)
    }

    var effectiveSelectionIDs: Set<UUID> {
        if !multiSelectedIDs.isEmpty { return multiSelectedIDs }
        return selectedID.map { [$0] } ?? []
    }

    /// The effective selection in the order the strip shows it, which is the
    /// order a multi-clip paste or copy delivers it in.
    var selectedItems: [ClipItem] {
        let selection = effectiveSelectionIDs
        return visibleItems.filter { selection.contains($0.id) }
    }

    func isSelected(_ id: UUID) -> Bool {
        if multiSelectedIDs.isEmpty { return selectedID == id }
        return multiSelectedIDs.contains(id)
    }

    func select(_ id: UUID) {
        selectedID = id
        selectionAnchorID = id
        multiSelectedIDs = []
        selectionIsPointerDriven = true
    }

    func toggleSelection(_ id: UUID) {
        guard visibleItems.contains(where: { $0.id == id }) else { return }
        if multiSelectedIDs.isEmpty, let sel = selectedID, sel != id,
           visibleItems.contains(where: { $0.id == sel }) {
            multiSelectedIDs = [sel]
        }
        if multiSelectedIDs.contains(id) {
            multiSelectedIDs.remove(id)
            if selectedID == id { selectedID = multiSelectedIDs.first ?? visibleItems.first?.id }
            if selectionAnchorID == id { selectionAnchorID = selectedID }
            if multiSelectedIDs.count <= 1 { multiSelectedIDs = [] }
        } else {
            multiSelectedIDs.insert(id)
            selectedID = id
            if selectionAnchorID == nil { selectionAnchorID = id }
            if multiSelectedIDs.count == 1 { multiSelectedIDs = [] }
        }
        selectionIsPointerDriven = true
    }

    func extendSelection(to id: UUID) {
        let items = visibleItems
        guard let targetIndex = items.firstIndex(where: { $0.id == id }) else { return }
        guard let anchor = selectionAnchorID ?? selectedID,
              let anchorIndex = items.firstIndex(where: { $0.id == anchor }) else {
            select(id)
            return
        }
        let range = items[min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)]
        multiSelectedIDs = Set(range.map(\.id))
        selectedID = id
        selectionAnchorID = anchor
        if multiSelectedIDs.count <= 1 { multiSelectedIDs = [] }
        selectionIsPointerDriven = true
    }

    /// Shift-arrow: moves the free end of the selection one clip over while
    /// the anchor stays put, so the range grows away from the anchor and
    /// shrinks back toward it the way a Finder list does.
    func extendSelection(by delta: Int) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        guard let id = selectedID, let idx = items.firstIndex(where: { $0.id == id }) else {
            selectFirst(); return
        }
        let next = max(0, min(items.count - 1, idx + delta))
        extendSelection(to: items[next].id)
        selectionIsPointerDriven = false
    }

    func clearMultiSelection() {
        multiSelectedIDs = []
        selectionAnchorID = selectedID
    }

    private func reconcileMultiSelection() {
        guard !multiSelectedIDs.isEmpty else { return }
        let remaining = visibleItems.map(\.id).filter(multiSelectedIDs.contains)
        guard let first = remaining.first, let last = remaining.last else {
            multiSelectedIDs = []
            selectFirst()
            return
        }
        multiSelectedIDs = Set(remaining)
        if selectedID.map(multiSelectedIDs.contains) != true {
            selectedID = selectionAnchorID == last ? first : last
        }
        if selectionAnchorID.map(multiSelectedIDs.contains) != true {
            selectionAnchorID = selectedID == first ? last : first
        }
        if first == last { multiSelectedIDs = [] }
    }

    func prepareForBarPresentation() {
        applyRetentionPolicy()
        // Every presentation starts from the full, unfiltered history - the
        // same contract the search query follows in `AppController.showBar`.
        typeFilter = nil
        clearMultiSelection()
        barPresentationToken &+= 1
        selectFirst()
    }

    func moveSelection(by delta: Int) {
        clearMultiSelection()
        let items = visibleItems
        guard !items.isEmpty else { return }
        guard let id = selectedID, let idx = items.firstIndex(where: { $0.id == id }) else {
            selectFirst(); return
        }
        let next = max(0, min(items.count - 1, idx + delta))
        selectedID = items[next].id
        selectionAnchorID = selectedID
    }

    func imageURL(for item: ClipItem) -> URL? {
        guard let name = item.imageFileName else { return nil }
        return imagesDir.appendingPathComponent(name)
    }

    func loadImage(for item: ClipItem) -> NSImage? {
        guard let url = imageURL(for: item) else { return nil }
        return NSImage(contentsOf: url)
    }

    func storeImageData(_ data: Data) -> String? {
        let name = "\(UUID().uuidString).png"
        let url = imagesDir.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return name
        } catch { return nil }
    }

    private func duplicateImageFile(_ item: ClipItem) -> String? {
        guard let src = imageURL(for: item), FileManager.default.fileExists(atPath: src.path) else { return nil }
        let name = "\(UUID().uuidString).png"
        let dst = imagesDir.appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: src, to: dst)
            return name
        } catch {
            return nil
        }
    }

    private func deleteImageFile(_ item: ClipItem) {
        guard let name = item.imageFileName else { return }
        let stillUsed = history.contains { $0.imageFileName == name }
            || pinboards.contains { $0.items.contains { $0.imageFileName == name } }
            || undoStack.retainsImageFile(named: name)
        if stillUsed { return }
        if let url = imageURL(for: item) { try? FileManager.default.removeItem(at: url) }
    }

    private struct Snapshot: Codable {
        var history: [ClipItem]
        var pinboards: [Pinboard]
    }

    private func load() {
        guard let snap = persistence.load(jsonURL: storeURL) else { return }
        history = snap.history
        pinboards = snap.pinboards
        selectFirst()
        searchIndex.warm(history + pinboards.flatMap(\.items))
    }

    /// Waits for queued background writes; tests and quit use it.
    func flushPendingWrites() { persistence.flush() }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persist(wait: false) }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Writes now and waits for the disk, for quit and mode switches.
    func saveNow() {
        saveWorkItem?.cancel()
        persist(wait: true)
        persistence.checkpoint()
    }

    /// Queues a write and returns at once; the bytes reach disk on the I/O queue.
    func saveInBackground() {
        saveWorkItem?.cancel()
        persist(wait: false)
    }

    private func persist(wait: Bool) {
        if !persistence.usesDatabase { ignoreWatchUntil = Date().addingTimeInterval(1.5) }
        persistence.save(history: history, pinboards: pinboards, jsonURL: storeURL, wait: wait) {
            NotificationCenter.default.post(name: .pestyStoreDidSave, object: nil)
        }
    }

    // MARK: - Remote (CloudKit) apply

    /// Applies decoded CloudKit clips. Dedupe by contentKey keeps the newer
    /// createdAt; insertion stays newest-first. Callers update their own
    /// last-synced bookkeeping so these changes do not loop back into sync.
    func applyRemote(clips: [(ClipItem, container: String, imageSourceURL: URL?)]) {
        guard !clips.isEmpty else { return }
        for entry in clips {
            let item = entry.0
            // The per-app exclusion list is local to each Mac and is not synced, so a
            // clip from an ignored app copied on another device would otherwise arrive
            // here and land in history anyway. A privacy filter that leaks across
            // devices is not a privacy filter.
            guard !Settings.shared.isIgnoringSourceApp(item.sourceBundleID) else { continue }
            if let src = entry.imageSourceURL, let name = item.imageFileName {
                let dst = imagesDir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dst)
                try? FileManager.default.copyItem(at: src, to: dst)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
            if entry.container == "history" {
                applyRemoteToHistory(item)
            } else if let boardID = UUID(uuidString: entry.container) {
                applyRemoteToPinboard(item, boardID: boardID)
            }
        }
        trimHistory()
        if selectedID == nil { selectFirst() }
        reconcileMultiSelection()
        scheduleSave()
    }

    func applyRemoteDeletes(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let set = Set(ids)
        let removedHistory = history.filter { set.contains($0.id) }
        history.removeAll { set.contains($0.id) }
        var removedPinned: [ClipItem] = []
        for i in pinboards.indices {
            removedPinned += pinboards[i].items.filter { set.contains($0.id) }
            pinboards[i].items.removeAll { set.contains($0.id) }
        }
        let removedBoards = pinboards.filter { set.contains($0.id) }
        pinboards.removeAll { set.contains($0.id) }
        if case .pinboard(let cur) = source, set.contains(cur) { source = .history }
        for item in removedHistory + removedPinned + removedBoards.flatMap(\.items) {
            deleteImageFile(item)
        }
        reconcileMultiSelection()
        if let sel = selectedID, set.contains(sel) { selectFirst() }
        scheduleSave()
    }

    /// Upserts pinboard name/color only; item membership syncs through clip records.
    func applyRemote(pinboards boards: [Pinboard]) {
        guard !boards.isEmpty else { return }
        for b in boards {
            if let i = pinboards.firstIndex(where: { $0.id == b.id }) {
                pinboards[i].name = b.name
                pinboards[i].colorHex = b.colorHex
            } else {
                pinboards.append(Pinboard(id: b.id, name: b.name, colorHex: b.colorHex, items: []))
            }
        }
        scheduleSave()
    }

    private func applyRemoteToHistory(_ item: ClipItem) {
        let replaced = history.filter { $0.id == item.id }
        history.removeAll { $0.id == item.id }
        let key = contentKey(item)
        if let dupIdx = history.firstIndex(where: { contentKey($0) == key }) {
            let dup = history[dupIdx]
            if dup.createdAt >= item.createdAt {
                deleteImageFile(item)
                for old in replaced { deleteImageFile(old) }
                return
            }
            history.remove(at: dupIdx)
            deleteImageFile(dup)
        }
        insertSortedByDate(item, into: &history)
        retentionPrunedRecordNames.remove(item.id.uuidString)
        // Same-id replace: drop the old image file unless something still uses it.
        for old in replaced { deleteImageFile(old) }
    }

    private func applyRemoteToPinboard(_ item: ClipItem, boardID: UUID) {
        // Placeholder board if the clip record arrives before its Pinboard record.
        if !pinboards.contains(where: { $0.id == boardID }) {
            pinboards.append(Pinboard(id: boardID, name: "Pinboard", items: []))
        }
        guard let i = pinboards.firstIndex(where: { $0.id == boardID }) else { return }
        // Legacy shared-id records: a pinboard clip also evicts the same id from history.
        var replaced = history.filter { $0.id == item.id }
        history.removeAll { $0.id == item.id }
        replaced += pinboards[i].items.filter { $0.id == item.id }
        pinboards[i].items.removeAll { $0.id == item.id }
        let key = contentKey(item)
        if let dupIdx = pinboards[i].items.firstIndex(where: { contentKey($0) == key }) {
            let dup = pinboards[i].items[dupIdx]
            if dup.createdAt >= item.createdAt {
                deleteImageFile(item)
                for old in replaced { deleteImageFile(old) }
                return
            }
            pinboards[i].items.remove(at: dupIdx)
            deleteImageFile(dup)
        }
        insertSortedByDate(item, into: &pinboards[i].items)
        retentionPrunedRecordNames.remove(item.id.uuidString)
        // Same-id replace: drop the old image file unless something still uses it.
        for old in replaced { deleteImageFile(old) }
    }

    private func insertSortedByDate(_ item: ClipItem, into items: inout [ClipItem]) {
        let idx = items.firstIndex(where: { $0.createdAt < item.createdAt }) ?? items.endIndex
        items.insert(item, at: idx)
    }

    func setICloudSync(_ enabled: Bool) {
        stopWatching()
        let target = (enabled ? ClipboardStore.iCloudBase : ClipboardStore.localBase) ?? ClipboardStore.localBase
        let newImages = target.appendingPathComponent("images", isDirectory: true)
        let newStore = target.appendingPathComponent("store.json")
        let fm = FileManager.default
        try? fm.createDirectory(at: newImages, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])

        // iCloud Drive syncs through store.json; on this Mac alone the store is SQLite.
        let useDatabase = !(enabled && ClipboardStore.iCloudBase != nil)
        if fm.fileExists(atPath: newStore.path),
           let data = try? Data(contentsOf: newStore),
           let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            copyImages(from: imagesDir, to: newImages)
            baseDir = target; imagesDir = newImages; storeURL = newStore
            persistence.switchMode(base: target, useDatabase: useDatabase)
            mergeExternal(snap)
            if useDatabase {
                saveNow()
                // Merged into the database: keep the file as a backup, never merge it twice.
                let backup = target.appendingPathComponent(ClipStorePersistence.migratedJSONName)
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: newStore, to: backup)
            }
        } else {
            copyImages(from: imagesDir, to: newImages)
            baseDir = target; imagesDir = newImages; storeURL = newStore
            persistence.switchMode(base: target, useDatabase: useDatabase)
            saveNow()
        }
        prepareDirectories()
        if enabled { startWatching() }
    }

    private func copyImages(from src: URL, to dst: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "png" {
            let target = dst.appendingPathComponent(f.lastPathComponent)
            if !fm.fileExists(atPath: target.path) { try? fm.copyItem(at: f, to: target) }
        }
    }

    private func contentKey(_ item: ClipItem) -> String {
        switch item.type {
        case .image: return "img:" + (item.imageHash ?? item.imageFileName ?? item.id.uuidString)
        case .color: return "col:" + (item.colorHex ?? "")
        case .file:  return "file:" + item.fileURLs.joined(separator: "|")
        default:     return "txt:" + (item.text ?? "")
        }
    }

    private func mergeExternal(_ snap: Snapshot) {
        let before = history.count
        var combined = (history + snap.history).sorted { $0.createdAt > $1.createdAt }
        var seen = Set<String>()
        var merged: [ClipItem] = []
        for it in combined where seen.insert(contentKey(it)).inserted { merged.append(it) }
        history = merged
        trimHistory()

        var byID: [UUID: Pinboard] = Dictionary(uniqueKeysWithValues: pinboards.map { ($0.id, $0) })
        for b in snap.pinboards {
            if var existing = byID[b.id] {
                for it in b.items where !existing.items.contains(where: { $0.sameContent(as: it) }) {
                    existing.items.append(it)
                }
                byID[b.id] = existing
            } else {
                byID[b.id] = b
            }
        }
        pinboards = pinboards.map { byID[$0.id] ?? $0 }
            + byID.values.filter { b in !pinboards.contains(where: { $0.id == b.id }) }

        combined.removeAll()
        selectFirst()
        if history.count != before || !snap.history.isEmpty { saveNow() }
    }

    private func startWatching() {
        stopWatching()
        let fd = open(storeURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            if Date() < self.ignoreWatchUntil { return }
            if let data = try? Data(contentsOf: self.storeURL),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                self.mergeExternal(snap)
            }
            self.startWatching()
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        fileWatch = src
    }

    private func stopWatching() {
        fileWatch?.cancel()
        fileWatch = nil
    }
}

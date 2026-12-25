import Foundation

/// Pure filtering and counting rules for the Paste Bar's strip.
///
/// The strip is narrowed in three layers, in this order: the selected source
/// (history or a pinboard), the content-type filter, then the text query.
/// Keeping those rules here instead of inside `ClipboardStore` makes them
/// directly unit-testable without touching the on-disk store singleton.
enum ClipFilter {
    /// Applies the active type filter and search query, in that order.
    ///
    /// The query keeps its existing semantics: trimmed, lowercased, and matched
    /// as a substring of `ClipItem.searchableText`.
    static func applying(type: ClipType?, searchText: String, to items: [ClipItem],
                         index: ClipSearchIndex? = nil) -> [ClipItem] {
        var result = items
        if let type {
            result = result.filter { $0.type == type }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return result }
        guard let index else { return result.filter { $0.searchableText.contains(query) } }
        let needle = ClipSearchIndex.normalized(query)
        return result.filter { index.matches(needle, in: $0) }
    }

    /// Number of clips per content type in one collection. Drives the filter
    /// chips' disabled state: a type the collection has never held cannot be
    /// selected into a dead end.
    static func typeCounts(in items: [ClipItem]) -> [ClipType: Int] {
        var counts: [ClipType: Int] = [:]
        for item in items {
            counts[item.type, default: 0] += 1
        }
        return counts
    }

    /// Every type the collection currently holds, in `ClipType.allCases` order.
    static func availableTypes(in items: [ClipItem]) -> [ClipType] {
        let counts = typeCounts(in: items)
        return ClipType.allCases.filter { counts[$0, default: 0] > 0 }
    }

    /// The next stop for the keyboard shortcut (⌘⇧F): All, then each type the
    /// collection actually contains, then All again - empty types are skipped
    /// rather than landing on a filter with nothing to show.
    static func nextTypeFilter(after current: ClipType?, available: [ClipType]) -> ClipType? {
        guard !available.isEmpty else { return nil }
        let order: [ClipType?] = [nil] + available.map(Optional.some)
        guard let index = order.firstIndex(of: current) else { return available[0] }
        return order[(index + 1) % order.count]
    }
}

/// Precomputed search keys, so a keystroke does not rebuild and lowercase
/// every clip's text. A key is `ClipItem.searchableText` in NFC as UTF-8
/// bytes, and matching is a byte substring search on it; an entry is rebuilt
/// only when one of the fields the key comes from changes.
final class ClipSearchIndex {
    fileprivate struct Fields: Equatable, Sendable {
        var title: String?
        var text: String?
        var app: String?
        var files: [String]
        var color: String?

        init(_ item: ClipItem) {
            title = item.customTitle
            text = item.text
            app = item.sourceAppName
            files = item.fileURLs
            color = item.colorHex
        }

        /// Same text as `ClipItem.searchableText`, built from the copied fields.
        var searchableText: String {
            [title, text, app, files.joined(separator: " "), color]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()
        }
    }

    fileprivate struct Entry: Sendable {
        var fields: Fields
        var key: [UInt8]
    }

    private var entries: [UUID: Entry] = [:]

    static func normalized(_ lowercased: String) -> [UInt8] {
        Array(lowercased.precomposedStringWithCanonicalMapping.utf8)
    }

    func key(for item: ClipItem) -> [UInt8] {
        let fields = Fields(item)
        if let entry = entries[item.id], entry.fields == fields { return entry.key }
        let key = Self.normalized(fields.searchableText)
        entries[item.id] = Entry(fields: fields, key: key)
        return key
    }

    func matches(_ needle: [UInt8], in item: ClipItem) -> Bool {
        guard !needle.isEmpty else { return true }
        let key = key(for: item)
        guard key.count >= needle.count else { return false }
        return key.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                memmem(hay.baseAddress, hay.count, pin.baseAddress, pin.count) != nil
            }
        }
    }

    /// Builds keys for `items` off the main thread, so the first keystroke
    /// does not pay for the whole history. Entries that changed in between
    /// are rebuilt on demand by `key(for:)`, which compares the fields.
    @MainActor
    func warm(_ items: [ClipItem]) {
        let snapshot = items.map { ($0.id, Fields($0)) }
        Task.detached(priority: .utility) {
            let built = snapshot.map { ($0.0, Entry(fields: $0.1, key: Self.normalized($0.1.searchableText))) }
            await MainActor.run {
                for (id, entry) in built where self.entries[id] == nil { self.entries[id] = entry }
            }
        }
    }

    /// Drops entries of clips that are gone once they outnumber the live ones.
    func prune(toFit items: [ClipItem]) {
        guard entries.count > max(64, items.count * 2) else { return }
        let live = Set(items.map(\.id))
        entries = entries.filter { live.contains($0.key) }
    }
}

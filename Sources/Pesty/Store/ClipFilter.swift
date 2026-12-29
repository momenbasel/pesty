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
    /// as a substring of `ClipItem.searchableText`. `extraText` adds what is
    /// known about a clip beyond its own fields, already lowercased: the text
    /// in an image, the title of a linked page.
    static func applying(type: ClipKind?, searchText: String, to items: [ClipItem],
                         extraText: (ClipItem) -> String? = { _ in nil }) -> [ClipItem] {
        var result = items
        if let type {
            result = result.filter(type.matches)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return result }
        return result.filter { $0.searchableText.contains(query) || extraText($0)?.contains(query) == true }
    }

    /// Number of clips per kind in one collection. A clip with a branch name
    /// counts as that and as its content type. Drives the filter
    /// chips' disabled state: a type the collection has never held cannot be
    /// selected into a dead end.
    static func typeCounts(in items: [ClipItem]) -> [ClipKind: Int] {
        var counts: [ClipKind: Int] = [:]
        for item in items {
            counts[ClipKind(item.type), default: 0] += 1
            if ClipKind.branch.matches(item) { counts[.branch, default: 0] += 1 }
        }
        return counts
    }

    /// Every kind the collection currently holds, in `ClipKind.allCases` order.
    static func availableTypes(in items: [ClipItem]) -> [ClipKind] {
        let counts = typeCounts(in: items)
        return ClipKind.allCases.filter { counts[$0, default: 0] > 0 }
    }

    /// The next stop for the keyboard shortcut (⌘⇧F): All, then each type the
    /// collection actually contains, then All again - empty types are skipped
    /// rather than landing on a filter with nothing to show.
    static func nextTypeFilter(after current: ClipKind?, available: [ClipKind]) -> ClipKind? {
        guard !available.isEmpty else { return nil }
        let order: [ClipKind?] = [nil] + available.map(Optional.some)
        guard let index = order.firstIndex(of: current) else { return available[0] }
        return order[(index + 1) % order.count]
    }
}

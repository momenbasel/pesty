import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Marks a drag that started on one of Pesty's own cards or tabs. Other
    /// apps do not know the types and read the clip's normal content instead.
    static let pestyClip = UTType(exportedAs: "com.greycorelabs.pesty.clip")
    static let pestyPinboard = UTType(exportedAs: "com.greycorelabs.pesty.pinboard")
}

/// What is being dragged inside the bar. The drop targets need it before the
/// drop, to show where it would land, and an item provider only hands over its
/// data afterwards. It can be left over from a cancelled drag, so every target
/// also checks the drag's own type before trusting it.
@Observable
@MainActor
final class BarDrag {
    static let shared = BarDrag()

    private(set) var clips: [ClipItem] = []
    private(set) var pinboardID: UUID?

    /// Dragging a card of the multi-selection takes the whole selection to a
    /// pinboard. Other apps still receive only the card under the pointer.
    func begin(_ item: ClipItem, in store: ClipboardStore) -> NSItemProvider {
        clips = store.multiSelectedIDs.contains(item.id) ? store.selectedItems : [item]
        pinboardID = nil
        let provider = ClipDragProvider.make(for: item)
        Self.mark(provider, as: .pestyClip)
        return provider
    }

    func begin(_ board: Pinboard) -> NSItemProvider {
        clips = []
        pinboardID = board.id
        let provider = NSItemProvider()
        Self.mark(provider, as: .pestyPinboard)
        return provider
    }

    func end() {
        clips = []
        pinboardID = nil
    }

    private static func mark(_ provider: NSItemProvider, as type: UTType) {
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            completion(Data([1]), nil)
            return nil
        }
    }
}

/// A pinboard's tab takes clips, which are pinned to it, and other tabs, which
/// move to its place.
struct PinboardTabDrop: DropDelegate {
    let board: Pinboard
    let store: ClipboardStore
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: [.pestyClip]) { return !BarDrag.shared.clips.isEmpty }
        guard info.hasItemsConforming(to: [.pestyPinboard]), let id = BarDrag.shared.pinboardID else { return false }
        return id != board.id
    }

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: info.hasItemsConforming(to: [.pestyClip]) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        defer { BarDrag.shared.end() }
        if info.hasItemsConforming(to: [.pestyClip]) {
            AppController.shared.pin(BarDrag.shared.clips, to: board)
        } else if let id = BarDrag.shared.pinboardID {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                store.movePinboard(id, toPlaceOf: board.id)
            }
        }
        return true
    }
}

/// Sorting the cards of a pinboard. The whole strip is one target, so a drop
/// between two cards counts as well as one on a card. Cards have a fixed width
/// and spacing, which makes the insertion point plain arithmetic.
struct PinboardStripDrop: DropDelegate {
    let store: ClipboardStore
    @Binding var insertionIndex: Int?

    /// The x of the gap in front of card `index`, in strip coordinates.
    static func gapX(_ index: Int) -> CGFloat {
        Theme.cardStripHorizontalPadding - Theme.cardSpacing / 2
            + CGFloat(index) * (Theme.cardWidth + Theme.cardSpacing)
    }

    static func insertionIndex(atX x: CGFloat, count: Int) -> Int {
        let slot = Theme.cardWidth + Theme.cardSpacing
        return min(max(Int(((x - gapX(0)) / slot).rounded()), 0), count)
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.pestyClip]) && !BarDrag.shared.clips.isEmpty && store.canReorderClips
    }

    func dropEntered(info: DropInfo) { update(info) }
    func dropExited(info: DropInfo) { insertionIndex = nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let index = Self.insertionIndex(atX: info.location.x, count: store.visibleItems.count)
        insertionIndex = nil
        defer { BarDrag.shared.end() }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) {
            store.moveClips(Set(BarDrag.shared.clips.map(\.id)), to: index)
        }
        return true
    }

    private func update(_ info: DropInfo) {
        let index = Self.insertionIndex(atX: info.location.x, count: store.visibleItems.count)
        if insertionIndex != index { insertionIndex = index }
    }
}

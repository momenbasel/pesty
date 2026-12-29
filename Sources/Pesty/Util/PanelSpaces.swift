import AppKit

extension NSWindow {
    /// Puts a hidden panel back on every Space. Call it right before ordering in.
    ///
    /// The window server can drop a long-lived panel from all Spaces but one while
    /// `collectionBehavior` still says `.canJoinAllSpaces`. The panel then opens on
    /// that one desktop only, so nothing appears over a full-screen app. AppKit does
    /// not notice (`isOnActiveSpace` stays true), and setting the same value again
    /// does nothing, so the behavior is cleared first.
    func rejoinAllSpaces() {
        guard !isVisible, collectionBehavior.contains(.canJoinAllSpaces) else { return }
        let behavior = collectionBehavior
        collectionBehavior = []
        collectionBehavior = behavior
    }
}

import AppKit
import SwiftUI

/// Select on the first click without waiting for the double-click recognizer.
/// A second click can still paste. Command-click toggles and Shift-click
/// extends the selection; Shift-Command-click pastes the clip as plain text,
/// and a Shift double-click does too, like Paste.
struct ClipCardInteractions: ViewModifier {
    let select: () -> Void
    let extendSelection: () -> Void
    let toggleSelection: () -> Void
    /// `true` asks for plain text, without formatting.
    let paste: (_ plainText: Bool) -> Void

    private var modifiers: NSEvent.ModifierFlags {
        NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    }

    func body(content: Content) -> some View {
        content
            .onTapGesture(count: 2) {
                let mods = modifiers.intersection([.command, .shift, .option, .control])
                if mods.isEmpty { paste(false) } else if mods == .shift { paste(true) }
            }
            .simultaneousGesture(TapGesture().onEnded {
                if modifiers.intersection([.command, .shift, .option, .control]) == [.command, .shift] {
                    paste(true)
                } else if modifiers.contains(.command) {
                    toggleSelection()
                } else if modifiers.contains(.shift) {
                    extendSelection()
                } else {
                    select()
                }
            })
    }
}

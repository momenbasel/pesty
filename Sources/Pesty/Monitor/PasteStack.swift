import AppKit
import Carbon.HIToolbox
import Observation

/// Copy several things one after another, then paste them in that order.
///
/// While the stack is active its first clip is what the clipboard holds, no
/// matter what was copied last. Each Command-V moves on to the next clip once
/// the app has had time to read the current one. The keystroke itself is only
/// observed: it reaches the app untouched, so pasting works as it always does,
/// and Pesty going wrong could never cost anyone their Command-V.
@Observable
@MainActor
final class PasteStack {
    static let shared = PasteStack()

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let clip: ClipItem
    }

    /// Marks the pasteboard contents the stack wrote, each with its own value.
    /// A change count cannot tell: the terminal bridge rewrites the clipboard
    /// in between, and carries this type along with the rest.
    static let markerType = NSPasteboard.PasteboardType("com.greycorelabs.pesty.stack")
    /// Nothing reports that a paste was read, so allow for a slow app.
    static let readInterval: Duration = .milliseconds(300)
    /// Longer than the gap between the steps of a multi-clip paste from the
    /// bar, which must not be interrupted.
    static let rearmInterval: Duration = .milliseconds(700)

    private(set) var isActive = false
    private(set) var entries: [Entry] = []

    @ObservationIgnored var onWrite: (Int) -> Void = { _ in }
    @ObservationIgnored var onActiveChange: (Bool) -> Void = { _ in }
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private var marker: String?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func start() {
        guard !isActive else { return }
        entries = []
        isActive = true
        onActiveChange(true)
    }

    /// The clipboard keeps what it holds.
    func stop() {
        guard isActive else { return }
        isActive = false
        entries = []
        marker = nil
        onActiveChange(false)
    }

    func append(_ clips: [ClipItem]) {
        guard isActive, !clips.isEmpty else { return }
        entries += clips.map { Entry(clip: $0) }
        arm()
    }

    func remove(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: index)
        if index == 0 { arm() }
    }

    func makeNext(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.insert(entries.remove(at: index), at: 0)
        arm()
    }

    func reverse() {
        entries.reverse()
        arm()
    }

    /// Moves on without pasting.
    func skip() {
        guard isActive, !entries.isEmpty else { return }
        entries.removeFirst()
        if entries.isEmpty { stop() } else { arm() }
    }

    var ownsPasteboard: Bool {
        marker != nil && pasteboard.string(forType: Self.markerType) == marker
    }

    /// Call when the user pressed Command-V in some app.
    func pasteObserved() {
        guard isActive, !entries.isEmpty else { return }
        if ownsPasteboard {
            let pasted = marker
            Task {
                try? await Task.sleep(for: Self.readInterval)
                // Unchanged means nothing was copied, and no quicker second
                // Command-V has moved the stack on already.
                if self.isActive, self.marker == pasted, self.ownsPasteboard { self.skip() }
            }
        } else {
            // Something else was pasted: a clip from the bar, or a password the
            // stack never saw. Put the next clip back afterwards.
            let change = pasteboard.changeCount
            Task {
                try? await Task.sleep(for: Self.rearmInterval)
                if self.isActive, self.pasteboard.changeCount == change { self.arm() }
            }
        }
    }

    /// Puts the first clip on the clipboard, passing over clips that cannot be
    /// written because their image is gone.
    private func arm() {
        guard isActive else { return }
        while let first = entries.first {
            let before = pasteboard.changeCount
            if PasteService.copy(first.clip, to: pasteboard) != before {
                let marker = first.id.uuidString + "/" + UUID().uuidString
                pasteboard.setString(marker, forType: Self.markerType)
                self.marker = marker
                onWrite(pasteboard.changeCount)
                return
            }
            entries.removeFirst()
        }
        marker = nil
    }

    /// Whether a key press is a paste. The character decides, so it works on
    /// layouts with V elsewhere; layouts without a Latin V go by the key.
    static func isPaste(characters: String?, keyCode: Int, flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.command), !flags.contains(.control) else { return false }
        if let character = characters?.lowercased().unicodeScalars.first, character.isASCII { return character == "v" }
        return keyCode == kVK_ANSI_V
    }
}

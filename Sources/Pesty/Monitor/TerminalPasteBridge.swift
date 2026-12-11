import AppKit
import CryptoKit

/// Lets ⌘V paste a copied image into a terminal.
///
/// A terminal's ⌘V pastes text only, so an image on the clipboard (a
/// screenshot, an image copied in a browser, an image clip from Pesty)
/// pastes nothing. Ghostty and most terminals paste a copied file as its
/// escaped path, and coding agents such as Claude Code attach an image
/// whose path is pasted. So while a terminal is frontmost, an image-only
/// clipboard gets a file URL as well, pointing to a PNG copy of the image
/// in the temporary folder. When another app comes to the front, the
/// clipboard goes back to the image alone, so that app pastes the image as
/// before and not a file.
@MainActor
final class TerminalPasteBridge {
    static let shared = TerminalPasteBridge()

    /// Apps whose ⌘V pastes text into a shell.
    static let terminalBundleIDs: Set<String> = [
        "com.mitchellh.ghostty",
        "dev.herdr.app",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "org.alacritty",
        "io.alacritty",
        "com.raphaelamorim.rio",
        "co.zeit.hyper",
        "com.termius-dmg.mac",
        "com.panic.Prompt3",
    ]

    /// Marks the bridge's own write, so it is never taken for a user copy.
    static let markerType = NSPasteboard.PasteboardType("com.greycorelabs.pesty.terminal-image")

    static func isTerminal(_ app: NSRunningApplication?) -> Bool {
        guard let id = app?.bundleIdentifier else { return false }
        return terminalBundleIDs.contains(id)
    }

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }
    /// The clipboard before the file URL was added, and the change count of
    /// the write that added it.
    private var original: (data: [(NSPasteboard.PasteboardType, Data)], changeCount: Int)?

    /// Call when an app comes to the front.
    func appActivated(_ app: NSRunningApplication, monitor: ClipboardMonitor) {
        if app.bundleIdentifier == Bundle.main.bundleIdentifier { return }
        if Self.isTerminal(app) {
            addFileURL(monitor: monitor)
        } else {
            restore(monitor: monitor)
        }
    }

    /// Call after the clipboard changed.
    func clipboardChanged(monitor: ClipboardMonitor) {
        guard Self.isTerminal(NSWorkspace.shared.frontmostApplication) else { return }
        addFileURL(monitor: monitor)
    }

    /// Adds a file URL to an image-only clipboard. Returns the new change
    /// count, or nil when the clipboard was left as it was.
    @discardableResult
    func addFileURL(monitor: ClipboardMonitor) -> Int? {
        guard let items = pasteboard.pasteboardItems, items.count == 1,
              let item = items.first else { return nil }
        let types = item.types
        guard types.contains(.png) || types.contains(.tiff) else { return nil }
        let blocked: [NSPasteboard.PasteboardType] = [
            .fileURL, .string, Self.markerType,
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        ]
        guard !types.contains(where: blocked.contains) else { return nil }

        let data = types
            .filter { !$0.rawValue.hasPrefix("dyn.") }
            .compactMap { type in item.data(forType: type).map { (type, $0) } }
        guard let png = Self.pngData(from: data), let url = Self.writeTemporaryPNG(png) else { return nil }

        let out = NSPasteboardItem()
        for (type, value) in data { out.setData(value, forType: type) }
        if !types.contains(.png) { out.setData(png, forType: .png) }
        out.setString(url.absoluteString, forType: .fileURL)
        out.setData(Data(), forType: Self.markerType)
        pasteboard.clearContents()
        pasteboard.writeObjects([out])
        let change = pasteboard.changeCount
        original = (data, change)
        monitor.suppressUntilChangeCount = change
        return change
    }

    /// Takes the file URL off again, if the clipboard is still the
    /// bridge's write.
    func restore(monitor: ClipboardMonitor) {
        guard let original else { return }
        self.original = nil
        guard pasteboard.changeCount == original.changeCount else { return }
        let out = NSPasteboardItem()
        for (type, value) in original.data { out.setData(value, forType: type) }
        pasteboard.clearContents()
        pasteboard.writeObjects([out])
        monitor.suppressUntilChangeCount = pasteboard.changeCount
    }

    static func pngData(from data: [(NSPasteboard.PasteboardType, Data)]) -> Data? {
        if let png = data.first(where: { $0.0 == .png })?.1 { return png }
        guard let tiff = data.first(where: { $0.0 == .tiff })?.1,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// A PNG named by its hash, so the same image is written once. The
    /// folder has no spaces in its path, so the pasted path needs no
    /// escaping, and macOS empties it on its own.
    static func writeTemporaryPNG(_ png: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-paste", isDirectory: true)
        let hash = SHA256.hash(data: png).prefix(8).map { String(format: "%02x", $0) }.joined()
        let url = dir.appendingPathComponent("pesty-\(hash).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try png.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch {
            return nil
        }
    }
}

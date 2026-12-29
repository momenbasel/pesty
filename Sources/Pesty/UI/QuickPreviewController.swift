import AppKit
import SwiftUI

/// The Space-bar preview: a panel above the Paste Bar showing the selected
/// clip. It never becomes key, so the bar keeps the keyboard: the arrows go on
/// moving the selection and the preview follows.
@MainActor
final class QuickPreviewController {
    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    static let margin: CGFloat = 16
    static let maximumSize = NSSize(width: 860, height: 640)
    static let minimumHeight: CGFloat = 240

    private var panel: PreviewPanel?

    var isVisible: Bool { panel?.isVisible == true }

    /// Centered over the bar, in what is left of the screen above it. On a
    /// screen too short for that it overlaps the bar rather than shrinking to
    /// something unreadable.
    static func frame(above bar: NSRect, in visible: NSRect) -> NSRect {
        let width = min(maximumSize.width, visible.width - 2 * margin)
        let room = visible.maxY - bar.maxY - 2 * margin
        let height = min(maximumSize.height, max(minimumHeight, room), visible.height - 2 * margin)
        let y = min(bar.maxY + margin, visible.maxY - margin - height)
        return NSRect(x: visible.midX - width / 2, y: y, width: width, height: height)
    }

    func show(above bar: NSWindow) {
        guard let screen = bar.screen ?? NSScreen.main else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.level = bar.level
        panel.setFrame(Self.frame(above: bar.frame, in: screen.visibleFrame), display: true)
        panel.contentView = NSHostingView(rootView: QuickPreviewView())
        panel.rejoinAllSpaces()
        panel.orderFrontRegardless()
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        // Release the decoded image instead of keeping it for a hidden panel.
        panel.contentView = nil
    }

    private func makePanel() -> PreviewPanel {
        let panel = PreviewPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }
}

private struct QuickPreviewView: View {
    private var store: ClipboardStore { ClipboardStore.shared }

    var body: some View {
        Group {
            if let item = store.selectedItem {
                // A new identity per clip, so the text of the next one starts
                // at its top instead of at the last scroll position.
                ClipPreviewView(item: item)
                    .id("\(item.id)|\(item.type.rawValue)|\(item.imageFileName ?? "")|\(item.imageHash ?? "")")
            } else {
                ContentUnavailableView("Nothing Selected", systemImage: "eye.slash")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .strokeBorder(.primary.opacity(0.14))
        }
    }
}

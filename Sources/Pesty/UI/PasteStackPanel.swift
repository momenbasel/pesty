import AppKit
import SwiftUI

/// The list of what is still to be pasted, in the corner of the screen. It
/// never takes the keyboard, so copying and pasting go on in the other app.
@MainActor
final class PasteStackPanelController {
    private final class StackPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// A window that is never key would otherwise swallow the first click.
    private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    static let size = NSSize(width: 290, height: 430)
    private var panel: StackPanel?

    func setVisible(_ visible: Bool) {
        guard visible else { panel?.orderOut(nil); return }
        let panel = panel ?? makePanel()
        self.panel = panel
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - Self.size.width - 16, y: frame.maxY - Self.size.height - 16))
        }
        panel.rejoinAllSpaces()
        panel.orderFrontRegardless()
    }

    private func makePanel() -> StackPanel {
        let panel = StackPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered,
                               defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = ClickThroughHostingView(rootView: PasteStackView(stack: .shared))
        return panel
    }
}

struct PasteStackView: View {
    let stack: PasteStack

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if stack.entries.isEmpty {
                Text("Copy several things in a row, then paste them in the same order with ⌘V.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(18)
            } else {
                list
                Divider()
                footer
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.14))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeOut(duration: 0.16), value: stack.entries)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill").foregroundStyle(Theme.selection)
            Text("Paste Stack").font(.system(size: 13, weight: .semibold))
            if !stack.entries.isEmpty {
                Text("\(stack.entries.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { stack.stop() } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("End Paste Stack")
            .accessibilityLabel("End Paste Stack")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(Array(stack.entries.enumerated()), id: \.element.id) { index, entry in
                    PasteStackRow(entry: entry, isNext: index == 0,
                                  makeNext: { stack.makeNext(entry.id) },
                                  remove: { stack.remove(entry.id) })
                }
            }
            .padding(6)
        }
        // As tall as its rows until it has to scroll.
        .frame(height: min(CGFloat(stack.entries.count) * 40 + 10, 330))
    }

    private var footer: some View {
        HStack {
            Button { stack.reverse() } label: { Label("Reverse Order", systemImage: "arrow.up.arrow.down") }
                .disabled(stack.entries.count < 2)
            Spacer()
            Button { stack.skip() } label: { Label("Skip", systemImage: "forward.end") }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }
}

private struct PasteStackRow: View {
    let entry: PasteStack.Entry
    let isNext: Bool
    let makeNext: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: isNext ? "arrow.right.circle.fill" : entry.clip.type.symbol)
                .foregroundStyle(isNext ? Theme.selection : .secondary)
                .frame(width: 18)
            Text(entry.clip.displayTitle)
                .font(.system(size: 12.5, weight: isNext ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if hovering {
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove from Paste Stack")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(isNext ? Theme.selection.opacity(0.13) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !isNext { makeNext() } }
        .help(isNext ? "Pasted next" : "Click to paste this next")
    }
}

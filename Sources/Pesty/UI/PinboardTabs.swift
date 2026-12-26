import SwiftUI

struct PinboardTabs: View {
    @Bindable private var store = ClipboardStore.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                pill(title: String(localized: "Clipboard"),
                     dot: nil,
                     icon: "clock",
                     selected: store.source == .history) {
                    store.source = .history; store.selectFirst()
                }

                ForEach(store.pinboards) { board in
                    PinboardTab(board: board, selected: store.source == .pinboard(board.id))
                }

                Button(action: addPinboard) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.chromeTextSecondary)
                        .frame(width: 26, height: 26)
                        .background(Theme.fieldBG, in: Circle())
                }
                .buttonStyle(.plain)
                .help("New Pinboard")
                .accessibilityLabel("New Pinboard")
            }
        }
    }

    private func pill(title: String, dot: Color?, icon: String? = nil,
                      selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TabPill(title: title, dot: dot, icon: icon, selected: selected)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .animation(.easeOut(duration: 0.15), value: selected)
    }

    private func addPinboard() {
        guard let name = TextPrompt.run(title: String(localized: "Create Pinboard"),
                                        message: String(localized: "Name")) else { return }
        let board = store.addPinboard(name: name)
        store.source = .pinboard(board.id)
        store.selectFirst()
    }

    static func menuIcon(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

private struct TabPill: View {
    let title: String
    let dot: Color?
    var icon: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
            }
            if let dot {
                Circle().fill(dot).frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(selected ? Theme.chromeTextPrimary : Theme.chromeTextSecondary)
        .padding(.horizontal, 12)
        .frame(height: 29)
        .background(selected ? Theme.pillSelected : Theme.pillBG, in: Capsule())
        .overlay {
            if selected { Capsule().strokeBorder(Theme.chromeTextPrimary.opacity(0.36), lineWidth: 1) }
        }
        .contentShape(Capsule())
    }
}

/// A pinboard's tab. Gestures rather than a Button, which would keep the mouse
/// to itself and never let a drag begin.
private struct PinboardTab: View {
    let board: Pinboard
    let selected: Bool
    @State private var targeted = false
    private var store: ClipboardStore { ClipboardStore.shared }

    var body: some View {
        TabPill(title: board.name, dot: board.color, selected: selected)
            .fixedSize()
            .overlay {
                if targeted { Capsule().strokeBorder(board.color, lineWidth: 2) }
            }
            .scaleEffect(targeted ? 1.06 : 1)
            .animation(.easeOut(duration: 0.15), value: selected)
            .animation(.easeOut(duration: 0.12), value: targeted)
            // Rename lived only in the context menu, which nobody found (#100).
            .onTapGesture(count: 2) { rename() }
            .simultaneousGesture(TapGesture().onEnded { open() })
            .onDrag { BarDrag.shared.begin(board) }
            .onDrop(of: [.pestyClip, .pestyPinboard],
                    delegate: PinboardTabDrop(board: board, store: store, targeted: $targeted))
            .help("Double-click to rename, right-click to change color, or drag to reorder")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open() }
            .contextMenu {
                Button("Rename…") { rename() }
                Picker("Pinboard Color", selection: Binding(
                    get: { board.colorHex.uppercased() },
                    set: { hex in
                        if let color = PinboardColor(rawValue: hex) {
                            store.setPinboardColor(board.id, to: color)
                        }
                    }
                )) {
                    ForEach(PinboardColor.allCases, id: \.self) { color in
                        Label {
                            Text(color.name)
                        } icon: {
                            Image(nsImage: PinboardTabs.menuIcon(color: NSColor(Color(hex: color.rawValue) ?? .accentColor)))
                                .renderingMode(.original)
                        }
                        .tag(color.rawValue)
                    }
                }
                .pickerStyle(.menu)
                Divider()
                Button("Delete Pinboard", role: .destructive) {
                    AppController.shared.requestCollectionDeletion(.pinboard(board.id))
                }
            }
    }

    private func open() {
        store.source = .pinboard(board.id)
        store.selectFirst()
    }

    private func rename() {
        if let name = TextPrompt.run(title: String(localized: "Rename Pinboard"),
                                     message: String(localized: "Enter a new name"),
                                     defaultValue: board.name) {
            store.renamePinboard(board.id, to: name)
        }
    }
}

@MainActor
enum TextPrompt {
    static func run(title: String, message: String, defaultValue: String = "") -> String? {
        AppController.shared.suppressAutoHide = true
        defer { AppController.shared.suppressAutoHide = false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }
}

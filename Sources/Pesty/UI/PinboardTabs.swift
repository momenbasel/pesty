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
                    pill(title: board.name,
                         dot: board.color,
                         selected: store.source == .pinboard(board.id)) {
                        store.source = .pinboard(board.id); store.selectFirst()
                    }
                    // Rename lived only in the context menu, which nobody found (#100).
                    .simultaneousGesture(TapGesture(count: 2).onEnded { rename(board) })
                    .help("Double-click to rename or right-click to change color")
                    .contextMenu {
                        Button("Rename…") { rename(board) }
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
                                    Image(nsImage: Self.menuIcon(color: NSColor(Color(hex: color.rawValue) ?? .accentColor)))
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

    private func rename(_ board: Pinboard) {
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

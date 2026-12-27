import SwiftUI

enum PinboardColor: String, CaseIterable {
    case blue = "#5B8DEF"
    case orange = "#E78827"
    case green = "#249F64"
    case purple = "#9564DE"
    case red = "#DC5057"
    case teal = "#149EAF"
    case pink = "#DB519A"

    var name: String {
        switch self {
        case .blue: return String(localized: "Blue")
        case .orange: return String(localized: "Orange")
        case .green: return String(localized: "Green")
        case .purple: return String(localized: "Purple")
        case .red: return String(localized: "Red")
        case .teal: return String(localized: "Teal")
        case .pink: return String(localized: "Pink")
        }
    }

    static func suggested(for boards: [Pinboard]) -> Self {
        let used = Set(boards.map { $0.colorHex.uppercased() })
        return allCases.first { !used.contains($0.rawValue) } ?? allCases[boards.count % allCases.count]
    }
}

struct Pinboard: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var colorHex: String
    var items: [ClipItem]

    init(id: UUID = UUID(), name: String, colorHex: String = PinboardColor.blue.rawValue, items: [ClipItem] = []) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.items = items
    }

    var color: Color { Color(hex: colorHex) ?? .accentColor }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: Double
        switch s.count {
        case 6:
            r = Double((v >> 16) & 0xFF) / 255
            g = Double((v >> 8) & 0xFF) / 255
            b = Double(v & 0xFF) / 255
            a = 1
        case 8:
            r = Double((v >> 24) & 0xFF) / 255
            g = Double((v >> 16) & 0xFF) / 255
            b = Double((v >> 8) & 0xFF) / 255
            a = Double(v & 0xFF) / 255
        default:
            return nil
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let r = Int(round(ns.redComponent * 255))
        let g = Int(round(ns.greenComponent * 255))
        let b = Int(round(ns.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

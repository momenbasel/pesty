import SwiftUI

enum Theme {
    static let cardWidth: CGFloat = 215
    static let cardSpacing: CGFloat = 28
    static let cornerRadius: CGFloat = 16
    static let cardCorner: CGFloat = 19
    static let headerHeight: CGFloat = 68
    static let fileIconSize: CGFloat = 64

    static let panelTint = Color(nsColor: .windowBackgroundColor).opacity(0.35)
    static let cardBody = Color.white.opacity(0.94)
    static let cardBorder = Color.black.opacity(0.12)
    static let selection = Color(red: 0.0, green: 0.478, blue: 1.0)
    static let selectedCardRing: CGFloat = 6
    // Leave 43 pt beyond the selected-card ring at either strip edge while
    // preserving the ScrollView's normal clipping behavior.
    static let cardStripHorizontalPadding: CGFloat = selectedCardRing + 43

    static let chromeTextPrimary = Color(nsColor: .labelColor)
    static let chromeTextSecondary = chromeTextPrimary.opacity(0.84)
    static let chromeTextTertiary = chromeTextPrimary.opacity(0.68)

    static let cardTextPrimary = Color.black.opacity(0.82)
    static let cardTextSecondary = Color.black.opacity(0.64)
    static let cardTextTertiary = Color.black.opacity(0.58)

    static func textColor(on background: Color) -> Color {
        guard let rgb = NSColor(background).usingColorSpace(.sRGB) else { return .white }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }

    static let fieldBG = chromeTextPrimary.opacity(0.09)
    static let pillBG = chromeTextPrimary.opacity(0.07)
    static let pillSelected = chromeTextPrimary.opacity(0.16)
}

extension Date {
    var clipRelative: String {
        let secs = -timeIntervalSinceNow
        switch secs {
        case ..<5:        return String(localized: "Now")
        case ..<60:       return String(localized: "\(Int(secs))s")
        case ..<3600:     return String(localized: "\(Int(secs / 60))m")
        case ..<86_400:   return String(localized: "\(Int(secs / 3600))h")
        case ..<604_800:  return String(localized: "\(Int(secs / 86_400))d")
        default:
            let f = DateFormatter()
            // Day and month in the order the language puts them.
            f.setLocalizedDateFormatFromTemplate("MMMd")
            return f.string(from: self)
        }
    }

    var clipRelativeLong: String {
        let secs = -timeIntervalSinceNow
        if secs < 8 { return String(localized: "Just now") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: self, relativeTo: Date())
    }
}

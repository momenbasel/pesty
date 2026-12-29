import SwiftUI

/// What the Paste Bar can be narrowed to: the content types, and branch names,
/// which are recognized in text and links rather than stored with the clip.
enum ClipKind: CaseIterable {
    case text, richText, link, image, file, color, branch

    init(_ type: ClipType) {
        switch type {
        case .text:     self = .text
        case .richText: self = .richText
        case .link:     self = .link
        case .image:    self = .image
        case .file:     self = .file
        case .color:    self = .color
        }
    }

    /// Nil for what is not a content type.
    private var type: ClipType? { ClipType.allCases.first { ClipKind($0) == self } }

    func matches(_ item: ClipItem) -> Bool {
        self == .branch ? GitBranch.name(in: item) != nil : ClipKind(item.type) == self
    }

    var label: String { type?.label ?? String(localized: "Branch") }
    var inlineLabel: String { type?.inlineLabel ?? ClipType.inline(label) }
    var accent: Color { type?.accent ?? Color(red: 0.94, green: 0.40, blue: 0.24) }
    var symbol: String { type?.symbol ?? "arrow.triangle.branch" }
}

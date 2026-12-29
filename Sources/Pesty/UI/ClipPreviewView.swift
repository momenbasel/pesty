import SwiftUI

struct ClipPreviewView: View {
    let item: ClipItem

    private var store: ClipboardStore { ClipboardStore.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: item.type.symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(item.type.accent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayTitle)
                        .font(.headline)
                        .lineLimit(2)
                    Text(item.type.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            if ClipPreviewProvider.showsImage(item) {
                // A picture is scaled to the window; only text needs to scroll.
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 400, minHeight: 260)
    }

    @ViewBuilder
    private var preview: some View {
        switch item.type {
        case .image:
            if let image = store.loadImage(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                unavailable(String(localized: "The original image is no longer available."))
            }
        case .color:
            VStack(alignment: .leading, spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(hex: item.colorHex ?? "#000000") ?? .black)
                    .frame(height: 180)
                Text(item.colorHex ?? String(localized: "Color"))
                    .font(.system(.title3, design: .monospaced))
                    .textSelection(.enabled)
            }
        case .file:
            VStack(alignment: .leading, spacing: 10) {
                if let url = ClipPreviewProvider.imageFileURL(for: item), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(item.fileURLs, id: \.self) { value in
                    let url = URL(string: value)
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "doc")
                            .foregroundStyle(.secondary)
                        Text(url?.path ?? value)
                            .textSelection(.enabled)
                    }
                }
            }
        case .text, .richText, .link:
            if let text = item.text, !text.isEmpty {
                if let image = store.linkPreviews.image(for: item) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let title = store.linkPreviews.preview(for: item)?.title {
                    Text(title).font(.title3.weight(.semibold)).textSelection(.enabled)
                }
                Text(text)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                unavailable(String(localized: "This clip has no text to preview."))
            }
        }
    }

    private func unavailable(_ message: String) -> some View {
        ContentUnavailableView("Preview Unavailable",
                               systemImage: "eye.slash",
                               description: Text(message))
    }
}

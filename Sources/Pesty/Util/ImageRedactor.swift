import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageRedactionStyle: String, CaseIterable, Equatable, Sendable {
    case blackout
    case pixelate
}

struct ImageRedaction: Identifiable, Equatable, Sendable {
    let id: UUID
    /// Normalized in full-image coordinates (`0...1`, top-left origin).
    var rect: CGRect
    var style: ImageRedactionStyle

    init(id: UUID = UUID(), rect: CGRect, style: ImageRedactionStyle) {
        self.id = id
        self.rect = rect
        self.style = style
    }
}

struct ImageEditState: Equatable, Sendable {
    static let fullCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let cropEpsilon: CGFloat = 1e-4

    /// Normalized crop area in full-image coordinates (`0...1`, top-left origin).
    var cropRect: CGRect = fullCrop
    var redactions: [ImageRedaction] = []

    var isCropped: Bool {
        abs(cropRect.minX) > Self.cropEpsilon
            || abs(cropRect.minY) > Self.cropEpsilon
            || abs(cropRect.width - 1) > Self.cropEpsilon
            || abs(cropRect.height - 1) > Self.cropEpsilon
    }

    var hasChanges: Bool {
        isCropped || !redactions.isEmpty
    }

    /// Integer pixel rectangle (top-left origin) clamped to the image bounds.
    func pixelCropRect(for imageSize: CGSize) -> CGRect {
        let fullW = max(1, Int(imageSize.width.rounded()))
        let fullH = max(1, Int(imageSize.height.rounded()))
        let clamped = ImageRedactor.clampUnitRect(cropRect)
        let x0 = min(fullW - 1, max(0, Int(floor(clamped.minX * CGFloat(fullW)))))
        let y0 = min(fullH - 1, max(0, Int(floor(clamped.minY * CGFloat(fullH)))))
        let x1 = max(x0 + 1, min(fullW, Int(ceil(clamped.maxX * CGFloat(fullW)))))
        let y1 = max(y0 + 1, min(fullH, Int(ceil(clamped.maxY * CGFloat(fullH)))))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    func outputPixelSize(for imageSize: CGSize) -> (width: Int, height: Int) {
        let rect = pixelCropRect(for: imageSize)
        return (Int(rect.width), Int(rect.height))
    }
}

struct ImageEditHistory: Equatable, Sendable {
    private static let limit = 100

    private(set) var current: ImageEditState
    private var undoStack: [ImageEditState] = []
    private var redoStack: [ImageEditState] = []

    init(_ initial: ImageEditState = ImageEditState()) {
        current = initial
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func commit(_ next: ImageEditState) {
        guard next != current else { return }
        undoStack.append(current)
        if undoStack.count > Self.limit {
            undoStack.removeFirst(undoStack.count - Self.limit)
        }
        redoStack.removeAll()
        current = next
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(current)
        current = previous
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(current)
        current = next
        return true
    }

    mutating func reset() {
        commit(ImageEditState())
    }
}

enum CropHandle: CaseIterable, Equatable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, inside
}

/// Crops images and permanently destroys pixels inside redacted areas.
/// All geometry uses normalized top-left coordinates (`0...1`) so preview and
/// full-resolution export agree regardless of window scale or Retina density.
enum ImageRedactor {
    /// Decodes an image at its full pixel resolution with EXIF orientation
    /// baked in so upright coordinates match what the user edits on screen.
    static func loadOrientedImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        if orientation == 1 {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let maxSide = max(width, height)
        if maxSide > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide
            ]
            if let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return oriented
            }
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Downscales very large screenshots for responsive interactive editing
    /// while keeping smaller images untouched.
    static func previewImage(from image: CGImage, maxSide: Int = 2048) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return image }
        let scale = Double(maxSide) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = makeRGBAContext(width: width, height: height, preferredColorSpace: image.colorSpace) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Renders the final cropped and redacted image at full resolution into a
    /// fresh pixel buffer, stripping any original pixels outside the crop and
    /// overwriting redacted regions irreversibly.
    static func render(_ image: CGImage, state: ImageEditState) -> CGImage? {
        let fullW = image.width
        let fullH = image.height
        guard fullW > 0, fullH > 0 else { return nil }

        let cropPixels = state.pixelCropRect(for: CGSize(width: fullW, height: fullH))
        guard let cropped = image.cropping(to: cropPixels) else { return nil }

        let cropX = Int(cropPixels.origin.x)
        let cropY = Int(cropPixels.origin.y)
        let cropW = cropped.width
        let cropH = cropped.height
        guard cropW > 0, cropH > 0,
              let context = makeRGBAContext(width: cropW, height: cropH, preferredColorSpace: image.colorSpace),
              let rawData = context.data else { return nil }

        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropW, height: cropH))

        let pixels = rawData.bindMemory(to: UInt8.self, capacity: cropW * cropH * 4)
        let bytesPerRow = context.bytesPerRow

        for redaction in state.redactions {
            let clamped = clampUnitRect(redaction.rect)
            guard clamped.width > 0, clamped.height > 0 else { continue }
            let x0 = max(0, min(cropW, Int(floor(clamped.minX * CGFloat(fullW))) - cropX))
            let y0 = max(0, min(cropH, Int(floor(clamped.minY * CGFloat(fullH))) - cropY))
            let x1 = max(0, min(cropW, Int(ceil(clamped.maxX * CGFloat(fullW))) - cropX))
            let y1 = max(0, min(cropH, Int(ceil(clamped.maxY * CGFloat(fullH))) - cropY))
            guard x1 > x0, y1 > y0 else { continue }

            switch redaction.style {
            case .blackout:
                applyBlackout(pixels: pixels, bytesPerRow: bytesPerRow, x0: x0, y0: y0, x1: x1, y1: y1)
            case .pixelate:
                let block = pixelBlockSize(forWidth: x1 - x0, height: y1 - y0,
                                           imageWidth: fullW, imageHeight: fullH)
                applyPixelate(pixels: pixels, bytesPerRow: bytesPerRow,
                              x0: x0, y0: y0, x1: x1, y1: y1, blockSize: block)
            }
        }

        return context.makeImage()
    }

    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Coarse enough that Retina text cannot be read back, scaled to both the
    /// full image and the selected rectangle.
    static func pixelBlockSize(forWidth width: Int, height: Int,
                               imageWidth: Int, imageHeight: Int) -> Int {
        let shortSide = max(1, min(width, height))
        let longSide = max(1, max(width, height))
        let imageScale = max(10, min(36, Int((Double(min(imageWidth, imageHeight)) / 50.0).rounded())))
        let rectScale = max(10, min(36, Int((Double(shortSide) * 0.4).rounded())))
        let ideal = max(imageScale, rectScale)
        return max(2, min(ideal, longSide))
    }

    static func clampUnitRect(_ rect: CGRect) -> CGRect {
        let standardized = rect.standardized
        let minX = min(1, max(0, standardized.minX))
        let minY = min(1, max(0, standardized.minY))
        let maxX = min(1, max(minX, standardized.maxX))
        let maxY = min(1, max(minY, standardized.maxY))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func normalizedRect(from start: CGPoint, to end: CGPoint,
                               clampedTo bounds: CGRect = ImageEditState.fullCrop) -> CGRect {
        let x0 = min(max(bounds.minX, min(start.x, end.x)), bounds.maxX)
        let y0 = min(max(bounds.minY, min(start.y, end.y)), bounds.maxY)
        let x1 = min(max(bounds.minX, max(start.x, end.x)), bounds.maxX)
        let y1 = min(max(bounds.minY, max(start.y, end.y)), bounds.maxY)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func mapViewportToImage(_ rect: CGRect, viewport: CGRect) -> CGRect {
        CGRect(
            x: viewport.minX + rect.minX * viewport.width,
            y: viewport.minY + rect.minY * viewport.height,
            width: rect.width * viewport.width,
            height: rect.height * viewport.height
        )
    }

    static func mapImageToViewport(_ rect: CGRect, viewport: CGRect) -> CGRect {
        guard viewport.width > 0, viewport.height > 0 else { return .zero }
        return CGRect(
            x: (rect.minX - viewport.minX) / viewport.width,
            y: (rect.minY - viewport.minY) / viewport.height,
            width: rect.width / viewport.width,
            height: rect.height / viewport.height
        )
    }

    /// Adjusts a normalized crop rectangle from a handle drag, keeping it inside
    /// `0...1` and at least `minNormalizedSize` wide and tall.
    static func adjustedCropRect(from initial: CGRect,
                                 handle: CropHandle,
                                 delta: CGSize,
                                 minNormalizedSize: CGSize) -> CGRect {
        let minW = min(1, max(1e-4, minNormalizedSize.width))
        let minH = min(1, max(1e-4, minNormalizedSize.height))
        var left = initial.minX
        var right = initial.maxX
        var top = initial.minY
        var bottom = initial.maxY

        switch handle {
        case .inside:
            let dx = min(1 - right, max(-left, delta.width))
            let dy = min(1 - bottom, max(-top, delta.height))
            left += dx
            right += dx
            top += dy
            bottom += dy
        case .topLeft:
            left = min(right - minW, max(0, left + delta.width))
            top = min(bottom - minH, max(0, top + delta.height))
        case .top:
            top = min(bottom - minH, max(0, top + delta.height))
        case .topRight:
            right = max(left + minW, min(1, right + delta.width))
            top = min(bottom - minH, max(0, top + delta.height))
        case .right:
            right = max(left + minW, min(1, right + delta.width))
        case .bottomRight:
            right = max(left + minW, min(1, right + delta.width))
            bottom = max(top + minH, min(1, bottom + delta.height))
        case .bottom:
            bottom = max(top + minH, min(1, bottom + delta.height))
        case .bottomLeft:
            left = min(right - minW, max(0, left + delta.width))
            bottom = max(top + minH, min(1, bottom + delta.height))
        case .left:
            left = min(right - minW, max(0, left + delta.width))
        }

        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private static func makeRGBAContext(width: Int, height: Int,
                                        preferredColorSpace: CGColorSpace?) -> CGContext? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        let bytesPerRow = width * 4
        if let cs = preferredColorSpace, cs.model == .rgb, cs.supportsOutput,
           let ctx = CGContext(data: nil, width: width, height: height,
                               bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                               space: cs, bitmapInfo: bitmapInfo) {
            return ctx
        }
        let fallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height,
                         bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                         space: fallback, bitmapInfo: bitmapInfo)
    }

    private static func applyBlackout(pixels: UnsafeMutablePointer<UInt8>,
                                      bytesPerRow: Int,
                                      x0: Int, y0: Int, x1: Int, y1: Int) {
        for y in y0..<y1 {
            let row = pixels + y * bytesPerRow
            for x in x0..<x1 {
                let offset = x * 4
                row[offset] = 0
                row[offset + 1] = 0
                row[offset + 2] = 0
                row[offset + 3] = 255
            }
        }
    }

    private static func applyPixelate(pixels: UnsafeMutablePointer<UInt8>,
                                      bytesPerRow: Int,
                                      x0: Int, y0: Int, x1: Int, y1: Int,
                                      blockSize: Int) {
        var by = y0
        while by < y1 {
            let byEnd = min(by + blockSize, y1)
            var bx = x0
            while bx < x1 {
                let bxEnd = min(bx + blockSize, x1)
                var sumR: UInt64 = 0
                var sumG: UInt64 = 0
                var sumB: UInt64 = 0
                var sumA: UInt64 = 0
                let count = UInt64((byEnd - by) * (bxEnd - bx))

                for y in by..<byEnd {
                    let row = pixels + y * bytesPerRow
                    for x in bx..<bxEnd {
                        let offset = x * 4
                        sumR += UInt64(row[offset])
                        sumG += UInt64(row[offset + 1])
                        sumB += UInt64(row[offset + 2])
                        sumA += UInt64(row[offset + 3])
                    }
                }

                let avgA = UInt8(min(255, (sumA + count / 2) / count))
                let avgR = min(avgA, UInt8(min(255, (sumR + count / 2) / count)))
                let avgG = min(avgA, UInt8(min(255, (sumG + count / 2) / count)))
                let avgB = min(avgA, UInt8(min(255, (sumB + count / 2) / count)))

                for y in by..<byEnd {
                    let row = pixels + y * bytesPerRow
                    for x in bx..<bxEnd {
                        let offset = x * 4
                        row[offset] = avgR
                        row[offset + 1] = avgG
                        row[offset + 2] = avgB
                        row[offset + 3] = avgA
                    }
                }

                bx = bxEnd
            }
            by = byEnd
        }
    }
}

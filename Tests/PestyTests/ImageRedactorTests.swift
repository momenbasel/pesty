import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Pesty

final class ImageRedactorTests: XCTestCase {
    private func makeTestImage(width: Int, height: Int, draw: (CGContext, Int, Int) -> Void) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: cs, bitmapInfo: info))
        draw(ctx, width, height)
        return try XCTUnwrap(ctx.makeImage())
    }

    /// Reads an RGBA pixel at top-left coordinates `(x, y)`.
    private func pixel(in image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: cs, bitmapInfo: info))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        let offset = y * ctx.bytesPerRow + x * 4
        return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
    }

    private func makeFourQuadrantImage(width: Int = 100, height: Int = 80) throws -> CGImage {
        try makeTestImage(width: width, height: height) { ctx, w, h in
            // CGContext drawing coordinates are bottom-left origin.
            // Top-left visually = y in [h/2, h): Red
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2))
            // Top-right visually: Green
            ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2))
            // Bottom-left visually: Blue
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
            // Bottom-right visually: Yellow
            ctx.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2))
        }
    }

    func testBlackoutUsesTopLeftCoordinatesAndPreservesOtherQuadrants() throws {
        let source = try makeFourQuadrantImage()
        let state = ImageEditState(
            cropRect: ImageEditState.fullCrop,
            redactions: [ImageRedaction(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), style: .blackout)]
        )

        let rendered = try XCTUnwrap(ImageRedactor.render(source, state: state))
        XCTAssertEqual(rendered.width, 100)
        XCTAssertEqual(rendered.height, 80)

        let topLeft = try pixel(in: rendered, x: 10, y: 10)
        XCTAssertEqual(topLeft.r, 0)
        XCTAssertEqual(topLeft.g, 0)
        XCTAssertEqual(topLeft.b, 0)
        XCTAssertEqual(topLeft.a, 255)

        let topRight = try pixel(in: rendered, x: 80, y: 10)
        XCTAssertEqual(topRight.r, 0)
        XCTAssertEqual(topRight.g, 255)
        XCTAssertEqual(topRight.b, 0)

        let bottomLeft = try pixel(in: rendered, x: 10, y: 65)
        XCTAssertEqual(bottomLeft.r, 0)
        XCTAssertEqual(bottomLeft.g, 0)
        XCTAssertEqual(bottomLeft.b, 255)

        let bottomRight = try pixel(in: rendered, x: 80, y: 65)
        XCTAssertEqual(bottomRight.r, 255)
        XCTAssertEqual(bottomRight.g, 255)
        XCTAssertEqual(bottomRight.b, 0)
    }

    func testPixelateDestroysFineStripesWithoutBleedingOutsideRect() throws {
        let source = try makeTestImage(width: 120, height: 120) { ctx, w, h in
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            for x in stride(from: 30, to: 90, by: 2) {
                ctx.fill(CGRect(x: x, y: 30, width: 1, height: 60))
            }
        }

        let state = ImageEditState(
            cropRect: ImageEditState.fullCrop,
            redactions: [ImageRedaction(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), style: .pixelate)]
        )
        let rendered = try XCTUnwrap(ImageRedactor.render(source, state: state))

        let outside = try pixel(in: rendered, x: 29, y: 60)
        XCTAssertEqual(outside.r, 255)
        XCTAssertEqual(outside.g, 255)
        XCTAssertEqual(outside.b, 255)

        let p1 = try pixel(in: rendered, x: 32, y: 32)
        let p2 = try pixel(in: rendered, x: 33, y: 32)
        XCTAssertEqual(p1.r, p2.r)
        XCTAssertEqual(p1.g, p2.g)
        XCTAssertEqual(p1.b, p2.b)
        XCTAssertGreaterThan(p1.r, 90)
        XCTAssertLessThan(p1.r, 170)
    }

    func testCropTranslatesRedactionsAndIgnoresOutsideOnes() throws {
        let source = try makeFourQuadrantImage(width: 100, height: 80)
        let state = ImageEditState(
            cropRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            redactions: [
                ImageRedaction(rect: CGRect(x: 0.0, y: 0.0, width: 0.2, height: 0.2), style: .blackout),
                ImageRedaction(rect: CGRect(x: 0.6, y: 0.6, width: 0.2, height: 0.2), style: .blackout)
            ]
        )

        let rendered = try XCTUnwrap(ImageRedactor.render(source, state: state))
        XCTAssertEqual(rendered.width, 50)
        XCTAssertEqual(rendered.height, 40)

        let insideRedaction = try pixel(in: rendered, x: 15, y: 15)
        XCTAssertEqual(insideRedaction.r, 0)
        XCTAssertEqual(insideRedaction.g, 0)
        XCTAssertEqual(insideRedaction.b, 0)

        let untouched = try pixel(in: rendered, x: 2, y: 2)
        XCTAssertEqual(untouched.r, 255)
        XCTAssertEqual(untouched.g, 255)
        XCTAssertEqual(untouched.b, 0)
    }

    func testLoadOrientedImageAppliesExifRotation() throws {
        let raw = try makeTestImage(width: 40, height: 20) { ctx, w, h in
            ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("rotated.jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: 6]
        CGImageDestinationAddImage(dest, raw, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let loaded = try XCTUnwrap(ImageRedactor.loadOrientedImage(from: url))
        XCTAssertEqual(loaded.width, 20)
        XCTAssertEqual(loaded.height, 40)
    }

    func testAdjustedCropRectClampsAndRespectsMinimumSize() {
        let initial = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let minSize = CGSize(width: 0.1, height: 0.1)

        let panned = ImageRedactor.adjustedCropRect(from: initial, handle: .inside,
                                                    delta: CGSize(width: 0.8, height: 0.8),
                                                    minNormalizedSize: minSize)
        XCTAssertEqual(panned.maxX, 1.0, accuracy: 1e-6)
        XCTAssertEqual(panned.maxY, 1.0, accuracy: 1e-6)
        XCTAssertEqual(panned.width, 0.5, accuracy: 1e-6)
        XCTAssertEqual(panned.height, 0.5, accuracy: 1e-6)

        let shrunk = ImageRedactor.adjustedCropRect(from: initial, handle: .topLeft,
                                                    delta: CGSize(width: 0.9, height: 0.9),
                                                    minNormalizedSize: minSize)
        XCTAssertEqual(shrunk.width, 0.1, accuracy: 1e-6)
        XCTAssertEqual(shrunk.height, 0.1, accuracy: 1e-6)
        XCTAssertEqual(shrunk.maxX, 0.7, accuracy: 1e-6)
        XCTAssertEqual(shrunk.maxY, 0.7, accuracy: 1e-6)
    }

    func testEditHistoryUndoRedoAndReset() {
        var history = ImageEditHistory()
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertFalse(history.current.hasChanges)

        var step1 = history.current
        step1.cropRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        history.commit(step1)

        var step2 = history.current
        step2.redactions.append(ImageRedaction(rect: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.1), style: .blackout))
        history.commit(step2)

        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(history.current.redactions.count, 1)

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, step1)
        XCTAssertTrue(history.canRedo)

        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current, step2)

        history.reset()
        XCTAssertFalse(history.current.hasChanges)
        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, step2)
    }

    @MainActor
    func testUpdateImageContentDeletesOldUnredactedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(baseDirectory: dir)
        let originalCG = try makeFourQuadrantImage(width: 60, height: 40)
        let originalPNG = try XCTUnwrap(ImageRedactor.pngData(from: originalCG))
        let originalName = try XCTUnwrap(store.storeImageData(originalPNG))
        let originalHash = ImageRedactor.sha256Hex(originalPNG)
        let clip = ClipItem(type: .image, imageFileName: originalName, imageHash: originalHash)
        store.addCaptured(clip)

        let originalURL = try XCTUnwrap(store.imageURL(for: clip))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))

        let editedCG = try XCTUnwrap(ImageRedactor.render(originalCG, state: ImageEditState(
            cropRect: ImageEditState.fullCrop,
            redactions: [ImageRedaction(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), style: .blackout)]
        )))
        let editedPNG = try XCTUnwrap(ImageRedactor.pngData(from: editedCG))

        XCTAssertTrue(store.updateImageContent(editedPNG, for: clip))
        let updated = try XCTUnwrap(store.item(withID: clip.id))
        XCTAssertEqual(updated.type, .image)
        XCTAssertNotEqual(updated.imageHash, originalHash)
        XCTAssertNotEqual(updated.imageFileName, originalName)

        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        let newURL = try XCTUnwrap(store.imageURL(for: updated))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newURL.path))
    }

    @MainActor
    func testUpdateFileImageLeavesDiskFileUntouchedAndSaveCopyPreservesOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let diskImageURL = dir.appendingPathComponent("screenshot.png")
        let sourceCG = try makeFourQuadrantImage(width: 80, height: 60)
        let originalDiskPNG = try XCTUnwrap(ImageRedactor.pngData(from: sourceCG))
        try originalDiskPNG.write(to: diskImageURL)

        let store = ClipboardStore(baseDirectory: dir.appendingPathComponent("store"))
        let fileClip = ClipItem(type: .file, text: "screenshot.png", fileURLs: [diskImageURL.absoluteString])
        store.addCaptured(fileClip)

        let croppedCG = try XCTUnwrap(ImageRedactor.render(sourceCG, state: ImageEditState(
            cropRect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
            redactions: []
        )))
        let croppedPNG = try XCTUnwrap(ImageRedactor.pngData(from: croppedCG))

        let copy = try XCTUnwrap(store.saveEditedImageCopy(croppedPNG, from: fileClip))
        XCTAssertEqual(store.history.count, 2)
        XCTAssertEqual(store.history.first?.id, copy.id)
        XCTAssertEqual(store.item(withID: fileClip.id)?.type, .file)

        let secondCropCG = try XCTUnwrap(ImageRedactor.render(sourceCG, state: ImageEditState(
            cropRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
            redactions: []
        )))
        let secondCropPNG = try XCTUnwrap(ImageRedactor.pngData(from: secondCropCG))
        XCTAssertTrue(store.updateImageContent(secondCropPNG, for: fileClip))

        let replaced = try XCTUnwrap(store.item(withID: fileClip.id))
        XCTAssertEqual(replaced.type, .image)
        XCTAssertTrue(replaced.fileURLs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: diskImageURL), originalDiskPNG)
    }

    @MainActor
    func testSaveEditedImageCopyInsidePinboardStaysInThatPinboard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(baseDirectory: dir)
        let board = store.addPinboard(name: "Screenshots")
        let sourceCG = try makeFourQuadrantImage(width: 60, height: 40)
        let originalPNG = try XCTUnwrap(ImageRedactor.pngData(from: sourceCG))
        let name = try XCTUnwrap(store.storeImageData(originalPNG))
        let original = ClipItem(type: .image, imageFileName: name, imageHash: ImageRedactor.sha256Hex(originalPNG))
        store.addCaptured(original)
        store.saveToPinboard(original, boardID: board.id)

        let pinned = try XCTUnwrap(store.pinboards.first?.items.first)
        let editedCG = try XCTUnwrap(ImageRedactor.render(sourceCG, state: ImageEditState(
            cropRect: CGRect(x: 0, y: 0, width: 0.5, height: 1),
            redactions: []
        )))
        let editedPNG = try XCTUnwrap(ImageRedactor.pngData(from: editedCG))

        let copy = try XCTUnwrap(store.saveEditedImageCopy(editedPNG, from: pinned))
        XCTAssertEqual(store.pinboards.first?.items.count, 2)
        XCTAssertEqual(store.pinboards.first?.items.first?.id, copy.id)
        XCTAssertEqual(store.history.count, 1)
    }
}

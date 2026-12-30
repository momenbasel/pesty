import AppKit
import XCTest
@testable import Pesty

@MainActor
final class PasteServiceImageFileTests: XCTestCase {
    private func tempFile(_ name: String, _ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    private func pngData() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    func testImageFileCarriesImageDataAndPath() throws {
        let url = try tempFile("shot.png", pngData())
        let item = try XCTUnwrap(PasteService.imageFileItem(for: [url]))
        XCTAssertNotNil(item.data(forType: .png))
        XCTAssertNotNil(item.data(forType: .tiff))
        XCTAssertEqual(item.string(forType: .fileURL), url.absoluteString)
        XCTAssertEqual(item.string(forType: .string), url.path)
    }

    func testNonImageFileIsLeftAlone() throws {
        let url = try tempFile("notes.txt", Data("hello".utf8))
        XCTAssertNil(PasteService.imageFileItem(for: [url]))
    }

    func testSeveralFilesAreLeftAlone() throws {
        let a = try tempFile("a.png", pngData())
        let b = try tempFile("b.png", pngData())
        XCTAssertNil(PasteService.imageFileItem(for: [a, b]))
    }

    func testMissingImageFileIsLeftAlone() {
        let url = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).png")
        XCTAssertNil(PasteService.imageFileItem(for: [url]))
    }
}

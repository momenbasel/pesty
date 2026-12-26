import AppKit
import XCTest
@testable import Pesty

@MainActor
final class LinkPreviewTests: XCTestCase {
    private func allows(_ string: String) throws -> Bool {
        LinkPreviewPolicy.allows(try XCTUnwrap(URL(string: string)))
    }

    func testOrdinaryPagesAreAllowed() throws {
        for link in ["https://github.com/momenbasel/pesty",
                     "https://www.heise.de/news/Ein-Artikel-mit-Titel-10123456.html",
                     "https://example.com/author/jane?page=2",
                     "https://developer.apple.com/documentation/linkpresentation"] {
            XCTAssertTrue(try allows(link), link)
        }
    }

    func testLinksThatMayHaveConsequencesAreNeverOpened() throws {
        for link in ["https://example.com/reset/abc",
                     "https://example.com/resetPassword?u=1",
                     "https://example.com/cb?code=123",
                     "https://example.com/x?access_token=1",
                     "https://login.example.com/",
                     "https://accounts.example.com/start",
                     "https://example.com/unsubscribe/42",
                     "https://example.com/verify-email",
                     "https://docs.example.com/d/1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms/edit",
                     "https://bucket.s3.amazonaws.com/a.png?X-Amz-Expires=60",
                     "https://user:pw@example.com/"] {
            XCTAssertFalse(try allows(link), link)
        }
    }

    func testLocalAndUnencryptedAddressesAreNeverOpened() throws {
        for link in ["http://example.com/", "https://localhost/", "https://192.168.1.1/", "https://[::1]/",
                     "https://nas.local/", "https://wiki.corp/", "https://intranet/", "https://example.com:8443/"] {
            XCTAssertFalse(try allows(link), link)
        }
    }

    private func makeStore(_ previews: [String: LinkPreview]) throws -> (LinkPreviewStore, URL, () -> [String: LinkPreview]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-links-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        var saved = previews
        return (LinkPreviewStore(directory: directory, previews: previews) { saved = $0 }, directory, { saved })
    }

    func testPreviewsShowOnlyWhileTurnedOnAndGoWithTheirClip() throws {
        let item = ClipItem(type: .link, text: "https://example.com/a")
        let (store, directory, saved) = try makeStore([
            "https://example.com/a": LinkPreview(title: "A", imageFileName: "a.jpg"),
            "https://example.com/b": LinkPreview(title: "B")
        ])
        let file = directory.appendingPathComponent("a.jpg")
        try Data([1]).write(to: file)

        XCTAssertNil(store.preview(for: item))
        store.enable()
        XCTAssertEqual(store.preview(for: item)?.title, "A")

        store.retain(["https://example.com/a"])
        XCTAssertEqual(Set(saved().keys), ["https://example.com/a"])
        store.retain([])
        XCTAssertTrue(saved().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTurningPreviewsOffRemovesEverything() throws {
        let (store, directory, saved) = try makeStore(["https://example.com/a": LinkPreview(title: "A")])
        store.enable()
        store.disableAndClear()
        XCTAssertTrue(saved().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testPicturesAreScaledDown() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 1000,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let small = try XCTUnwrap(LinkPreviewStore.downsample(png).flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertEqual(small.pixelsWide, 640)
        XCTAssertEqual(small.pixelsHigh, 320)
        XCTAssertNil(LinkPreviewStore.downsample(Data("no image".utf8)))
    }
}

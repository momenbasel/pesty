import XCTest

final class LocalizationTests: XCTestCase {
    private func strings(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("packaging/Resources/\(language).lproj/Localizable.strings")
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], language)
    }

    /// The conversions of a format string in argument order. A translation may
    /// reorder them with positions, but must take the same arguments.
    private func arguments(_ format: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: "%(?:(\\d+)\\$)?(lld|@)")
        let text = format as NSString
        let found = regex.matches(in: format, range: NSRange(location: 0, length: text.length)).enumerated().map { index, match in
            let position = match.range(at: 1)
            return (position.location == NSNotFound ? index + 1 : Int(text.substring(with: position))!,
                    text.substring(with: match.range(at: 2)))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func testTranslationsTakeTheSameArgumentsAsTheirKeys() throws {
        for language in ["de", "zh-Hans"] {
            for (key, value) in try strings(language) {
                XCTAssertFalse(value.isEmpty, "\(language): \(key)")
                XCTAssertEqual(try arguments(key), try arguments(value), "\(language): \(key)")
            }
        }
    }

    /// Every key German has is one Chinese should have, and the other way
    /// round, except for leftovers of the removed iCloud Drive sync.
    func testLanguagesCoverTheSameTexts() throws {
        let german = Set(try strings("de").keys)
        let chinese = Set(try strings("zh-Hans").keys)
        XCTAssertEqual(german.subtracting(chinese), [])
        XCTAssertEqual(chinese.subtracting(german).filter { !$0.contains("iCloud") }, [])
    }
}

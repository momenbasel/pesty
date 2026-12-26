import AppKit
import ImageIO
import Observation
import Vision

/// The text found in image clips, so a screenshot can be searched for what it
/// says. Recognition runs on this Mac with Vision, one image at a time in the
/// background, and nothing is synced.
///
/// Results are keyed by content, not by clip: a pinned copy shares the text of
/// its original. They live beside the clips in the library and go when the last
/// clip showing that image does.
@Observable
@MainActor
final class ImageTextIndex {
    static let metadataKey = "image-text"

    private(set) var texts: [String: String]
    /// Search asks for every clip on every keystroke.
    @ObservationIgnored private var lowercased: [String: String]
    @ObservationIgnored private var queue: [(key: String, url: URL)] = []
    /// Queued, in progress, or unreadable: not to be tried again this session.
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var persistTask: Task<Void, Never>?
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private let persist: ([String: String]) -> Void
    @ObservationIgnored private let recognize: @Sendable (URL) async -> String?

    init(texts: [String: String],
         recognize: @escaping @Sendable (URL) async -> String? = ImageTextRecognizer.text(in:),
         persist: @escaping ([String: String]) -> Void) {
        self.texts = texts
        lowercased = texts.mapValues { $0.lowercased() }
        self.recognize = recognize
        self.persist = persist
    }

    static func key(for item: ClipItem) -> String? {
        if item.type == .image { return (item.imageHash ?? item.imageFileName).map { "image:" + $0 } }
        return ClipPreviewProvider.imageFileURL(for: item).map { "file:" + $0.path }
    }

    func searchText(for item: ClipItem) -> String? {
        guard !lowercased.isEmpty, let key = Self.key(for: item) else { return nil }
        return lowercased[key]
    }

    /// The text of one image, for copying it: what the index already has, or a
    /// fresh reading, which also works while searching images is turned off.
    /// Nil when the image cannot be read, empty when it has no text.
    func text(for item: ClipItem, url: URL?) async -> String? {
        if let known = Self.key(for: item).flatMap({ texts[$0] }) { return known }
        guard let url else { return nil }
        return await recognize(url)
    }

    func hasRead(_ item: ClipItem) -> Bool {
        Self.key(for: item).map { texts[$0] != nil } ?? false
    }

    func start() { isRunning = true }

    /// Turning the feature off also forgets what it found.
    func stopAndClear() {
        isRunning = false
        worker?.cancel()
        worker = nil
        queue = []
        seen = []
        guard !texts.isEmpty else { return }
        texts = [:]
        lowercased = [:]
        flush()
    }

    func enqueue(_ item: ClipItem, url: URL?) {
        guard isRunning, let url, let key = Self.key(for: item),
              texts[key] == nil, seen.insert(key).inserted else { return }
        queue.append((key, url))
        work()
    }

    /// Drops the text of images no clip shows any more.
    func retain(_ keys: Set<String>) {
        queue.removeAll { !keys.contains($0.key) }
        seen.formIntersection(keys)
        let stale = texts.keys.filter { !keys.contains($0) }
        guard !stale.isEmpty else { return }
        for key in stale {
            texts[key] = nil
            lowercased[key] = nil
        }
        flush()
    }

    /// Writes pending results now, before the app quits.
    func flush() {
        persistTask?.cancel()
        persistTask = nil
        persist(texts)
    }

    private func work() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                let text = await self.recognize(next.url)
                // The clip may have been deleted, or the feature turned off,
                // while Vision was reading.
                guard !Task.isCancelled else { return }
                if let text, self.seen.contains(next.key) {
                    self.texts[next.key] = text
                    self.lowercased[next.key] = text.lowercased()
                    self.schedulePersist()
                }
            }
            if !Task.isCancelled { self?.worker = nil }
        }
    }

    /// The first run reads a whole library of images; write in batches.
    private func schedulePersist() {
        guard persistTask == nil else { return }
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}

enum ImageTextRecognizer {
    /// Large enough for the small print of a full-screen Retina capture.
    private static let maxPixels = 4096

    /// Nil when the image cannot be read, empty when it has no text.
    @Sendable
    static func text(in url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: autoreleasepool { recognize(url) })
            }
        }
    }

    private static func recognize(_ url: URL) -> String? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        if let supported = try? request.supportedRecognitionLanguages() {
            request.recognitionLanguages = languages(preferred: Locale.preferredLanguages, supported: supported)
        }
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    /// The user's languages first, then English, which most software speaks.
    static func languages(preferred: [String], supported: [String]) -> [String] {
        var result: [String] = []
        for language in preferred + ["en-US"] {
            let match = supported.first { $0 == language }
                ?? supported.first { language.hasPrefix($0) }
                ?? supported.first { $0.prefix(2) == language.prefix(2) }
            if let match, !result.contains(match) { result.append(match) }
        }
        return result
    }
}

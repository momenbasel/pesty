import XCTest
import Darwin
@testable import Pesty

/// Opt-in benchmarks against a copy of a real Pesty data folder.
///
///     PESTY_BENCH_DIR=/path/to/copy swift test --filter StoreBenchmarks
///
/// The folder is copied again into a temporary directory for every run, so the
/// benchmarks never write to the folder they are pointed at.
@MainActor
final class StoreBenchmarks: XCTestCase {
    private var workDir: URL!

    override func setUp() async throws {
        guard let src = ProcessInfo.processInfo.environment["PESTY_BENCH_DIR"] else {
            throw XCTSkip("set PESTY_BENCH_DIR to a copy of a Pesty data folder")
        }
        // Keep the whole history, as the real app does with "Age of clips: 1 month".
        Settings.shared.historyRetentionMode = .timeInterval
        Settings.shared.historyRetentionDays = 0
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesty-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: src), to: workDir)
    }

    override func tearDown() async throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    private static func diskBytesWritten() -> UInt64 {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? info.ri_diskio_byteswritten : 0
    }

    private func ms(_ body: () throws -> Void) rethrows -> Double {
        let t = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000
    }

    private func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        for _ in 0..<runs { samples.append(try ms(body)) }
        samples.sort()
        return samples[samples.count / 2]
    }

    private func bytesOnDisk() -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: workDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in e where url.deletingLastPathComponent().lastPathComponent != "images" {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    /// Steady-state memory: a store loaded from data that is already in its
    /// own format (a first load migrates, so it is done and dropped first).
    func testSteadyFootprint() async throws {
        do { let first = ClipboardStore(baseDirectory: workDir); first.saveNow() }
        try await Task.sleep(nanoseconds: 300_000_000)
        let before = Self.footprintMB()
        var store: ClipboardStore? = ClipboardStore(baseDirectory: workDir)
        let loaded = Self.footprintMB()
        try await Task.sleep(nanoseconds: 800_000_000)
        let warmed = Self.footprintMB()
        store?.searchText = "pass"
        _ = store?.visibleItems
        let searched = Self.footprintMB()
        print(String(format: "BENCH steady: +%.1f MB after load, +%.1f MB after idle warm-up, +%.1f MB after a search (%d clips)",
                     loaded - before, warmed - before, searched - before, store?.history.count ?? 0))
        store = nil
    }

    func testReport() async throws {
        var lines: [String] = []
        func log(_ s: String) { lines.append(s); print("BENCH " + s) }

        let before = Self.footprintMB()
        var store: ClipboardStore!
        let loadMs = ms { store = ClipboardStore(baseDirectory: workDir) }
        let after = Self.footprintMB()
        log(String(format: "load: %.1f ms, %d clips, footprint +%.1f MB (total %.1f MB)",
                   loadMs, store.history.count, after - before, after))

        // Second load, warm caches (closer to a relaunch).
        let reloadMs = median(3) { _ = ClipboardStore(baseDirectory: workDir) }
        log(String(format: "reload (median of 3): %.1f ms", reloadMs))

        // Cost of persisting one new clip: the capture plus the write it triggers.
        store.saveNow()
        let sizeBefore = bytesOnDisk()
        var captureMs: [Double] = []
        var persistMs: [Double] = []
        var mainMs: [Double] = []
        let written0 = Self.diskBytesWritten()
        for i in 0..<10 {
            let item = ClipItem(type: .text, text: "benchmark clip \(i) \(UUID().uuidString)")
            captureMs.append(ms { store.addCaptured(item) })
            persistMs.append(ms { store.saveNow() })
        }
        let written1 = Self.diskBytesWritten()
        let written2 = Self.diskBytesWritten()
        let wal = workDir.appendingPathComponent("store.sqlite-wal")
        func walSize() -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: wal.path))?[.size] as? Int) ?? 0
        }
        let wal0 = walSize()
        for i in 0..<10 {
            store.addCaptured(ClipItem(type: .text, text: "background clip \(i) \(UUID().uuidString)"))
            mainMs.append(ms { store.saveInBackground() })
            store.flushPendingWrites()
        }
        let written3 = Self.diskBytesWritten()
        log("disk bytes written per clip, normal path (process I/O counter): \((written3 - written2) / 10)")
        if FileManager.default.fileExists(atPath: wal.path) {
            log("WAL bytes appended per clip, normal path: \((walSize() - wal0) / 10)")
        }
        store.saveNow()
        captureMs.sort(); persistMs.sort(); mainMs.sort()
        let sizeAfter = bytesOnDisk()
        log(String(format: "capture (median): %.2f ms main thread", captureMs[5]))
        log(String(format: "persist one clip, waiting for disk (median): %.1f ms", persistMs[5]))
        log(String(format: "persist one clip, main thread cost of the normal path (median): %.2f ms", mainMs[5]))
        log("disk bytes written per clip (process I/O counter): \((written1 - written0) / 10)")
        log("store bytes on disk: \(sizeBefore) -> \(sizeAfter)")

        // Let background work started at load (search index warm-up) finish,
        // as it would while the app idles before the first search.
        try await Task.sleep(nanoseconds: 500_000_000)
        log(String(format: "footprint before search: %.1f MB", Self.footprintMB()))

        // Strip and search: what a render or a keystroke recomputes.
        let visibleMs = median(21) { _ = store.visibleItems }
        log(String(format: "visibleItems, no query (median): %.2f ms", visibleMs))
        let selectedMs = median(21) { _ = store.selectedItem }
        log(String(format: "selectedItem (median): %.2f ms", selectedMs))
        let countsMs = median(21) { _ = store.typeCounts }
        log(String(format: "typeCounts (median): %.2f ms", countsMs))

        let word = "password"
        var perKey: [Double] = []
        for n in 1...word.count {
            store.searchText = String(word.prefix(n))
            perKey.append(ms { _ = store.visibleItems })
        }
        perKey.sort()
        log(String(format: "search per keystroke, median %.2f ms, max %.2f ms",
                   perKey[perKey.count / 2], perKey.last!))
        store.searchText = "zzzz-no-match"
        log(String(format: "search no match (median): %.2f ms", median(11) { _ = store.visibleItems }))
        store.searchText = ""

        // Moving the selection is one arrow key.
        let moveMs = median(21) { store.moveSelection(by: 1) }
        log(String(format: "moveSelection (median): %.2f ms", moveMs))

        log(String(format: "footprint at end: %.1f MB", Self.footprintMB()))
        let out = ProcessInfo.processInfo.environment["PESTY_BENCH_OUT"]
        if let out { try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
    }
}

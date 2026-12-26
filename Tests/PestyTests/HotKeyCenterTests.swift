import Carbon.HIToolbox
import XCTest
@testable import Pesty

final class HotKeyCenterTests: XCTestCase {
    @MainActor
    func testWakeRetryDoesNotUnregisterAnAlreadyReleasedHandle() throws {
        let backend = Backend()
        let center = backend.makeCenter()
        center.reload(Backend.original)
        backend.blocked = Backend.original
        center.reload(Backend.original)
        XCTAssertNil(backend.active)
        XCTAssertEqual(backend.released, [1])

        backend.blocked = nil
        try backend.runRetry()
        XCTAssertEqual(backend.active, Backend.original)
        XCTAssertEqual(backend.released, [1])
        XCTAssertTrue(backend.retries.isEmpty)
    }

    @MainActor
    func testFailedUpdateKeepsThePreviousShortcutRegistered() {
        let backend = Backend()
        let center = backend.makeCenter()
        center.reload(Backend.original)
        backend.blocked = Backend.newCombo
        XCTAssertFalse(center.update(Backend.newCombo))
        XCTAssertEqual(backend.active, Backend.original)
        XCTAssertTrue(backend.released.isEmpty)
        XCTAssertTrue(backend.retries.isEmpty)

        backend.blocked = nil
        XCTAssertTrue(center.update(Backend.newCombo))
        XCTAssertEqual(backend.active, Backend.newCombo)
        XCTAssertEqual(backend.released, [1])
        XCTAssertEqual(backend.operations, ["register 1", "register 3", "release 1"])
    }

    @MainActor
    func testOldRetryCannotOverrideNewSettingsEvenWhenKeyCodeIsZero() throws {
        let backend = Backend()
        let center = backend.makeCenter()
        backend.blocked = Backend.original
        center.reload(Backend.original)
        XCTAssertTrue(center.update(Backend.newCombo))
        try backend.runRetry()
        XCTAssertEqual(backend.active, Backend.newCombo)
        XCTAssertEqual(backend.attempts, [Backend.original, Backend.newCombo])
        XCTAssertTrue(backend.released.isEmpty)
    }

    @MainActor
    func testFailedUpdateDoesNotCancelWakeRecovery() throws {
        let backend = Backend()
        let center = backend.makeCenter()
        backend.blocked = Backend.original
        center.reload(Backend.original)
        backend.blocked = Backend.newCombo
        XCTAssertFalse(center.update(Backend.newCombo))

        try backend.runRetry()
        XCTAssertEqual(backend.active, Backend.original)
        XCTAssertTrue(backend.retries.isEmpty)
    }

    @MainActor
    func testRetriesAreBoundedWhenShortcutStaysUnavailable() throws {
        let backend = Backend()
        let center = backend.makeCenter()
        backend.blocked = Backend.original
        center.reload(Backend.original)
        for _ in 0..<5 { try backend.runRetry() }
        XCTAssertNil(backend.active)
        XCTAssertEqual(backend.attempts.count, 6)
        XCTAssertTrue(backend.retries.isEmpty)
    }

    @MainActor
    private final class Backend {
        static let original = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey))
        static let newCombo = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | optionKey))

        var blocked: HotKeyCenter.Combo?
        var attempts: [HotKeyCenter.Combo] = []
        var released: [Int] = []
        var operations: [String] = []
        var retries: [HotKeyCenter.RetryAction] = []
        private var registrations: [EventHotKeyRef: HotKeyCenter.Combo] = [:]

        var active: HotKeyCenter.Combo? { registrations.values.first }

        func makeCenter() -> HotKeyCenter {
            HotKeyCenter(register: { [self] combo, id in
                attempts.append(combo)
                guard combo != blocked else { return nil }
                let handle = EventHotKeyRef(bitPattern: Int(id))!
                XCTAssertNil(registrations[handle])
                registrations[handle] = combo
                operations.append("register \(id)")
                return handle
            }, unregister: { [self] handle in
                let removed = registrations.removeValue(forKey: handle)
                XCTAssertNotNil(removed)
                released.append(Int(bitPattern: handle))
                operations.append("release \(Int(bitPattern: handle))")
            }, scheduleRetry: { [self] action in
                retries.append(action)
            })
        }

        func runRetry() throws {
            _ = try XCTUnwrap(retries.first)
            retries.removeFirst()()
        }
    }
}

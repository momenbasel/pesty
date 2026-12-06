import AppKit
import Carbon.HIToolbox
import os

@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    var onTrigger: (() -> Void)?

    struct Combo: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    typealias RetryAction = @MainActor @Sendable () -> Void

    private var registration: (combo: Combo, ref: EventHotKeyRef)?
    private var handlerRef: EventHandlerRef?
    private var reloadGeneration: UInt = 0
    private var nextHotKeyID: UInt32 = 0
    private let register: (Combo, UInt32) -> EventHotKeyRef?
    private let unregister: (EventHotKeyRef) -> Void
    private let scheduleRetry: (@escaping RetryAction) -> Void

    private convenience init() {
        self.init(register: Self.registerWithCarbon,
                  unregister: { _ = UnregisterEventHotKey($0) },
                  scheduleRetry: { action in
                      DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: action)
                  })
    }

    init(register: @escaping (Combo, UInt32) -> EventHotKeyRef?,
         unregister: @escaping (EventHotKeyRef) -> Void,
         scheduleRetry: @escaping (@escaping RetryAction) -> Void) {
        self.register = register
        self.unregister = unregister
        self.scheduleRetry = scheduleRetry
    }

    func start() {
        installHandlerIfNeeded()
        reload()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: OSType(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            DispatchQueue.main.async { HotKeyCenter.shared.onTrigger?() }
            return noErr
        }, 1, &spec, nil, &handlerRef)
    }

    func reload() {
        let settings = Settings.shared
        guard let keyCode = UInt32(exactly: settings.hotkeyKeyCode),
              let modifiers = UInt32(exactly: settings.hotkeyModifiers) else { return }
        reload(Combo(keyCode: keyCode, modifiers: modifiers))
    }

    func reload(_ combo: Combo) {
        reloadGeneration &+= 1
        // After wake, even the unchanged shortcut may need a fresh registration.
        if let registration, registration.combo == combo {
            self.registration = nil
            unregister(registration.ref)
        }
        retryReload(combo, generation: reloadGeneration, retriesLeft: 5)
    }

    func update(_ combo: Combo) -> Bool {
        guard replaceRegistration(with: combo) else { return false }
        reloadGeneration &+= 1
        return true
    }

    private func retryReload(_ combo: Combo, generation: UInt, retriesLeft: Int) {
        if replaceRegistration(with: combo) { return }
        guard retriesLeft > 0 else { return }
        scheduleRetry { [weak self] in
            guard let self, self.reloadGeneration == generation else { return }
            self.retryReload(combo, generation: generation, retriesLeft: retriesLeft - 1)
        }
    }

    private func replaceRegistration(with combo: Combo) -> Bool {
        if registration?.combo == combo { return true }
        // Keep a different shortcut live until its replacement is registered.
        nextHotKeyID &+= 1
        guard let ref = register(combo, nextHotKeyID) else { return false }
        let previous = registration
        registration = (combo, ref)
        if let previous { unregister(previous.ref) }
        return true
    }

    private static func registerWithCarbon(_ combo: Combo, hotKeyID: UInt32) -> EventHotKeyRef? {
        let id = EventHotKeyID(signature: 0x50535459, id: hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Logger(subsystem: "com.greycorelabs.pesty", category: "HotKey")
                .error("Unable to register global hotkey (key code \(combo.keyCode), modifiers \(combo.modifiers), status \(status))")
            return nil
        }
        return ref
    }

    static func describe(keyCode: Int, modifiers: Int) -> String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey  != 0 { s += "⌥" }
        if modifiers & shiftKey   != 0 { s += "⇧" }
        if modifiers & cmdKey     != 0 { s += "⌘" }
        s += keyName(for: keyCode)
        return s
    }

    static func keyName(for keyCode: Int) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_Space: String(localized: "Space"), kVK_Return: "↩", kVK_Escape: "⎋",
            kVK_ANSI_Period: ".", kVK_ANSI_Comma: ",", kVK_ANSI_Slash: "/"
        ]
        return map[keyCode] ?? "?"
    }
}

import AppKit
import Carbon.HIToolbox
import LyrisKit
import Observation

/// 'LYRS': marks hot keys registered by Lyris.
private let hotkeySignature: OSType = 0x4C59_5253

/// System-wide shortcuts through `RegisterEventHotKey`, the public API that
/// needs no Accessibility or Input Monitoring permission. Only the exact
/// combination reaches Lyris; other key presses are never seen.
@MainActor
@Observable
final class HotkeyCenter {
    /// Actions whose shortcut could not be registered, usually because
    /// another app already holds it.
    private(set) var failures: Set<HotkeyAction> = []

    @ObservationIgnored var onAction: ((HotkeyAction) -> Void)?
    @ObservationIgnored private var bindings: [HotkeyAction: KeyCombo] = [:]
    @ObservationIgnored private var registered: [HotkeyAction: EventHotKeyRef] = [:]
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var suspensions = 0

    func register(_ bindings: [HotkeyAction: KeyCombo]) {
        self.bindings = bindings
        apply()
    }

    /// Releases every shortcut while one is being recorded in Settings, so
    /// pressing the current combination records it instead of running it.
    func suspend() {
        suspensions += 1
        apply()
    }

    func resume() {
        suspensions = max(0, suspensions - 1)
        apply()
    }

    private func apply() {
        for ref in registered.values {
            UnregisterEventHotKey(ref)
        }
        registered.removeAll()
        guard suspensions == 0, !bindings.isEmpty else {
            if !failures.isEmpty { failures = [] }
            return
        }
        installHandlerIfNeeded()
        var failed = Set<HotkeyAction>()
        for (action, combo) in bindings where combo.isAllowed {
            guard let index = HotkeyAction.allCases.firstIndex(of: action) else { continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: hotkeySignature, id: UInt32(index + 1))
            let status = RegisterEventHotKey(
                UInt32(combo.keyCode),
                combo.carbonModifiers,
                id,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registered[action] = ref
            } else {
                failed.insert(action)
            }
        }
        if failed != failures { failures = failed }
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                )
                guard status == noErr, id.signature == hotkeySignature else { return OSStatus(eventNotHandledErr) }
                let center = Unmanaged<HotkeyCenter>.fromOpaque(context).takeUnretainedValue()
                let number = Int(id.id)
                // Carbon delivers hot keys on the main thread.
                MainActor.assumeIsolated {
                    center.fire(number)
                }
                return noErr
            },
            1,
            &spec,
            context,
            &handler
        )
    }

    private func fire(_ number: Int) {
        let actions = HotkeyAction.allCases
        guard number >= 1, number <= actions.count else { return }
        onAction?(actions[number - 1])
    }
}

extension KeyCombo {
    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.control) { flags |= controlKey }
        return UInt32(flags)
    }

    /// The combination of a key press.
    init(event: NSEvent) {
        var modifiers: Modifiers = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self.init(keyCode: event.keyCode, modifiers: modifiers)
    }
}

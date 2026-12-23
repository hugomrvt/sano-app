import Foundation
import Carbon.HIToolbox

/// A global keyboard shortcut: a virtual key code plus a Carbon modifier mask
/// (`cmdKey | shiftKey | optionKey | controlKey`). Stored as raw integers so it
/// round-trips through `UserDefaults` without a Codable blob, and so it can be
/// handed straight to `RegisterEventHotKey` by the (later) real `HotkeyManager`.
public struct HotkeyShortcut: Sendable, Hashable, Codable {
    /// Carbon virtual key code (e.g. `kVK_ANSI_D`).
    public var keyCode: UInt32
    /// Carbon modifier mask (e.g. `cmdKey | shiftKey`).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// The default "open dashboard" combo: ⌘⇧D. Bound but DISABLED by default
    /// (`AppSettings.openDashboardHotkeyEnabled == false`) so nothing is grabbed
    /// until the user opts in.
    public static let defaultOpenDashboard = HotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_D),
        modifiers: UInt32(cmdKey | shiftKey)
    )

    /// Best-effort human-readable form for the Settings UI, e.g. "⌘⇧D".
    public var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey)  != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey)   != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey)     != 0 { s += "⌘" }
        s += Self.keyName(keyCode)
        return s
    }

    /// Minimal virtual-key-code → label map covering the keys the default and the
    /// common rebinds use. Unknown codes render as "·" so the field never blanks.
    private static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_A: "A"; case kVK_ANSI_B: "B"; case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"; case kVK_ANSI_E: "E"; case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"; case kVK_ANSI_H: "H"; case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"; case kVK_ANSI_K: "K"; case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"; case kVK_ANSI_N: "N"; case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"; case kVK_ANSI_Q: "Q"; case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"; case kVK_ANSI_T: "T"; case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"; case kVK_ANSI_W: "W"; case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"; case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"; case kVK_ANSI_1: "1"; case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"; case kVK_ANSI_4: "4"; case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"; case kVK_ANSI_7: "7"; case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_Space: "␣"; case kVK_Return: "↩"; case kVK_Escape: "⎋"
        default: "·"
        }
    }
}

/// App-side registrar for global hotkeys (R-HOTKEY).
///
/// Uses Carbon `RegisterEventHotKey` rather than an `NSEvent` global monitor: it
/// needs **no Accessibility permission** and actually *consumes* the combo (the
/// keystroke does not also leak to the focused app). A single application-level
/// Carbon event handler fans `kEventHotKeyPressed` out to the per-binding action
/// by the hot-key id. Carbon delivers these on the main run loop, so the handler
/// hops back onto the main actor before invoking the (UI-touching) action.
///
/// Registration is best-effort: if `RegisterEventHotKey` fails (e.g. the combo is
/// already owned system-wide) the action is simply not bound — nothing throws and
/// the app keeps running.
@MainActor
final class HotkeyManager {

    /// Identifies a registered binding. The raw `id` is the Carbon hot-key id used
    /// to route a fired event back to its action.
    enum Binding: String, CaseIterable, Sendable {
        case openDashboard

        /// Stable Carbon hot-key id (1-based; 0 is avoided as a sentinel).
        var hotKeyID: UInt32 {
            switch self {
            case .openDashboard: 1
            }
        }
    }

    /// A live Carbon registration: the opaque ref (for `UnregisterEventHotKey`) plus
    /// the action to run when the combo fires.
    private struct Registration {
        let ref: EventHotKeyRef
        let action: () -> Void
    }

    /// FourCharCode app signature stamped on every `EventHotKeyID` ('STRX').
    private static let signature: OSType = {
        let scalars: [OSType] = "STRX".utf8.map(OSType.init)
        return scalars.reduce(0) { ($0 << 8) | $1 }
    }()

    /// Live registrations keyed by Carbon hot-key id, so a fired event (which only
    /// carries the id) can find its action.
    private var registrations: [UInt32: Registration] = [:]

    /// The single shared Carbon event handler, installed lazily on first register.
    private var eventHandler: EventHandlerRef?

    init() {}

    /// Register (or replace) a global hotkey for `binding`. Replaces any existing
    /// registration for the same binding first, so it is safe to call on every
    /// settings change. Silently no-ops if Carbon refuses the combo.
    func register(_ binding: Binding, shortcut: HotkeyShortcut, action: @escaping () -> Void) {
        unregister(binding)
        installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: binding.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            // Registration failed (combo taken, bad modifiers, …). Leave it unbound.
            return
        }
        registrations[binding.hotKeyID] = Registration(ref: ref, action: action)
    }

    /// Remove the global hotkey for `binding`, if any.
    func unregister(_ binding: Binding) {
        guard let registration = registrations.removeValue(forKey: binding.hotKeyID) else { return }
        UnregisterEventHotKey(registration.ref)
    }

    /// Tear down all registrations (the shared handler is left installed for reuse).
    func unregisterAll() {
        for registration in registrations.values {
            UnregisterEventHotKey(registration.ref)
        }
        registrations.removeAll()
    }

    /// Invoke the action bound to a fired hot-key id. Called on the main actor.
    fileprivate func handle(id: UInt32) {
        registrations[id]?.action()
    }

    /// Install the one application-wide `kEventHotKeyPressed` handler, once. The
    /// handler is a capture-free C function (so it bridges to `@convention(c)`); the
    /// manager is threaded through via the `userData` pointer.
    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var firedID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &firedID
                )
                guard err == noErr else { return err }
                // Carbon dispatches hot keys on the main run loop, so we are already on
                // the main thread; assert the isolation and run the action synchronously.
                let id = firedID.id
                MainActor.assumeIsolated {
                    let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                    manager.handle(id: id)
                }
                return noErr
            },
            1,
            &spec,
            selfPtr,
            &eventHandler
        )
    }
}

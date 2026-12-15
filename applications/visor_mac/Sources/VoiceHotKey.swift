// One global hot key, registered with Carbon (RegisterEventHotKey): no
// Accessibility or Input Monitoring permission, in or out of the sandbox
// (Manager, 15 Dec 2026). Its presses and releases are told on the main actor.
// Registering one another app holds (ChatGPT's app takes ⌥Space) fails, and
// says so.

import Carbon.HIToolbox
import Foundation

@MainActor
final class VoiceHotKey {
    enum Edge { case pressed, released }

    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let told: @MainActor (Edge) -> Void

    init(told: @escaping @MainActor (Edge) -> Void) { self.told = told }

    /// Registers `key`, in place of any before; why it couldn't, or nil.
    func register(_ key: VoiceShortcutKey) -> String? {
        unregister()
        if handler == nil { installHandler() }
        var made: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x5649_5352), id: 1)  // "VISR"
        let status = RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &made)
        switch status {
        case noErr:
            reference = made
            return nil
        case OSStatus(eventHotKeyExistsErr):
            return "\(key.display) is taken by another app (ChatGPT's app uses ⌥Space): choose another shortcut."
        default:
            return "\(key.display) couldn't be registered (error \(status)): choose another shortcut."
        }
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }

    private func installHandler() {
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event, let data else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let address = UInt(bitPattern: data)
            // Carbon calls on the main thread; told on the main actor, as a job of its own.
            Task { @MainActor in
                guard let raw = UnsafeMutableRawPointer(bitPattern: address) else { return }
                Unmanaged<VoiceHotKey>.fromOpaque(raw).takeUnretainedValue().told(pressed ? .pressed : .released)
            }
            return noErr
        }, types.count, &types, me, &handler)
    }
}

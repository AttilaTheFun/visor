// Settings › General › Voice: the voice shortcut (MacVoiceShortcut), shown,
// recorded anew (the next key pressed with a modifier, or a function key),
// reset to ⌥Space or turned off; and why it isn't registered, if another app
// holds it.

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct VoiceShortcutSection: View {
    @State private var key = VoiceShortcutKey.current
    @State private var recording = false
    @State private var monitor: Any?
    private var shortcut: MacVoiceShortcut { .shared }

    var body: some View {
        Section {
            LabeledContent("Voice Shortcut") {
                HStack {
                    Text(recording ? "Press a shortcut…" : (key?.display ?? "Off"))
                        .monospaced()
                        .foregroundStyle(key == nil && !recording ? .secondary : .primary)
                    Button(recording ? "Cancel" : "Record…") { recording ? stopRecording() : startRecording() }
                    if key != .standard {
                        Button("Reset") { set(.standard) }
                    }
                    if key != nil {
                        Button("Turn Off") { set(nil) }
                    }
                }
            }
            .accessibilityIdentifier("settings-voice-shortcut")
            if let problem = shortcut.problem {
                Text(problem).font(.caption).foregroundColor(.red)
            }
            Text("Hold it anywhere to dictate into the session on screen, and let go to put the words in its draft; tap it to talk hands-free, and press it again to stop.")
                .font(.caption).foregroundColor(.secondary)
        } header: {
            Text("Voice")
        }
        .onDisappear { stopRecording() }
    }

    private func set(_ new: VoiceShortcutKey?) {
        VoiceShortcutKey.current = new
        key = new
        shortcut.apply()
    }

    /// The next key pressed in Visor's window, with ⌘, ⌥ or ⌃ (or a function
    /// key alone), is the shortcut; Escape cancels. A local monitor: no permission.
    private func startRecording() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let isFunction = VoiceShortcutKey.functionKeys.contains(Int(event.keyCode))
            guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) || isFunction else { return nil }
            let modifiers = VoiceShortcutKey.carbonModifiers(command: flags.contains(.command), option: flags.contains(.option),
                                                             control: flags.contains(.control), shift: flags.contains(.shift))
            set(VoiceShortcutKey(keyCode: UInt32(event.keyCode), modifiers: modifiers))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

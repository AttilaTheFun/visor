// The Mac's push-to-talk from anywhere (docs/voice-input.md): a global hot key
// (⌥Space unless chosen otherwise, VoiceShortcutKey) that dictates into the
// session on screen, even with Visor's window behind another app's. Held, it
// listens until let go; tapped, it listens hands-free until pressed again.
// What was heard (and cleaned) goes into that session's draft
// (VisorStore.dictated), and Visor's window comes forward with it, so nothing
// is sent until the person sends it. The menu bar's eye is a waveform while
// it listens.

import AppKit
import Foundation
import Observation
import VisorClient
import VisorServices

@MainActor @Observable
final class MacVoiceShortcut {
    static let shared = MacVoiceShortcut()

    enum Phase: Equatable {
        case idle
        case listening(handsFree: Bool)
        case transcribing
    }

    private(set) var phase = Phase.idle
    /// Why the shortcut isn't registered (another app holds it), or nil.
    private(set) var problem: String?
    @ObservationIgnored private var store: VisorStore?
    @ObservationIgnored private var pressedAt: Date?
    @ObservationIgnored private lazy var hotKey = VoiceHotKey { [weak self] edge in self?.edge(edge) }

    /// A press shorter than this is a tap: hands-free.
    static let tapLength: TimeInterval = 0.35

    /// The shortcut registered, for `store`'s session on screen.
    func start(store: VisorStore) {
        self.store = store
        apply()
    }

    /// The shortcut as Settings has it now: registered, or not.
    func apply() {
        guard let key = VoiceShortcutKey.current, VisorHost.dictation != nil else {
            hotKey.unregister()
            problem = nil
            return
        }
        problem = hotKey.register(key)
        if let problem { NSLog("Visor: voice shortcut: %@", problem) }
    }

    private func edge(_ edge: VoiceHotKey.Edge) {
        switch (phase, edge) {
        case (.idle, .pressed): begin()
        case (.listening(handsFree: false), .released):
            let held = Date().timeIntervalSince(pressedAt ?? Date())
            if held < Self.tapLength { phase = .listening(handsFree: true) } else { finish() }
        case (.listening(handsFree: true), .pressed): finish()
        default: break
        }
    }

    private func begin() {
        guard let dictation = VisorHost.dictation, let store,
              let server = store.viewedServer, let session = store.viewedSession else {
            // No session on screen to dictate into: Visor's window, to open one.
            NSSound.beep()
            AppDelegate.showMainWindow()
            return
        }
        guard dictation.readiness == .ready else {
            // The model isn't here yet: the window, where the composer's microphone asks.
            NSSound.beep()
            AppDelegate.showMainWindow()
            return
        }
        pressedAt = Date()
        phase = .listening(handsFree: false)
        target = (server, session)
        Task {
            do {
                try await dictation.start()
            } catch {
                fail("\(error)")
            }
        }
    }

    @ObservationIgnored private var target: (server: String, session: String)?

    private func finish() {
        guard let dictation = VisorHost.dictation, let target else { return reset() }
        phase = .transcribing
        Task {
            do {
                let result = try await dictation.finish()
                store?.dictated = DictatedText(server: target.server, session: target.session, text: result.text)
                AppDelegate.showMainWindow()
                reset()
            } catch {
                fail("\(error)")
            }
        }
    }

    private func fail(_ why: String) {
        NSLog("Visor: voice shortcut: %@", why)
        VisorHost.dictation?.cancel()
        NSSound.beep()
        reset()
    }

    private func reset() {
        phase = .idle
        pressedAt = nil
        target = nil
    }
}

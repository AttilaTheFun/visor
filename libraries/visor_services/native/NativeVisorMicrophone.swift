// The microphone on Apple's devices, for voice input (docs/voice-input.md):
// an audio engine tap, its buffers converted to 16 kHz mono floats as they
// come, and their loudness for the composer's meter. On a phone the audio
// session is taken for recording while listening and given back after; a Mac
// has no session.
//
// The engine lives in an actor of its own (MicrophoneEngine), never on the
// main thread: AVAudioEngine's start blocks while it sets the device up, and
// on a Mac run from the main actor it left the main thread's executor
// broken, every later MainActor.assumeIsolated crashing (SwiftUI's hit
// testing at the next click; a Mac VM, 15 Dec 2026).

import AVFoundation

@MainActor
public final class NativeVisorMicrophone: VisorMicrophone {
    private let engine = MicrophoneEngine()

    public init() {}

    public func start(heard: @escaping @Sendable ([Float]) -> Void, level: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard await Self.microphoneAuthorized() else {
            throw VisorDictationRefused("The microphone is not allowed for Visor: allow it in System Settings › Privacy & Security › Microphone.")
        }
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        try await engine.start(heard: heard, level: level)
    }

    public func stop() {
        let engine = self.engine
        Task {
            await engine.stop()
            #if !os(macOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    private static func microphoneAuthorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await withCheckedContinuation { Self.askForMicrophone($0) }
        default: return false
        }
    }

    /// Asks for the microphone outside the main actor, its answer handed to
    /// `continuation`: the system answers on a queue of its own (TCC's), as
    /// the Speech framework's permission was asked after 0.29.
    nonisolated private static func askForMicrophone(_ continuation: CheckedContinuation<Bool, Never>) {
        AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
    }
}

/// The audio engine and its tap, off the main thread.
actor MicrophoneEngine {
    private var engine: AVAudioEngine?

    func start(heard: @escaping @Sendable ([Float]) -> Void, level: @escaping @MainActor @Sendable (Double) -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // The device's own format: none (no input device, a Mac VM) is said,
        // never a tap made on a format that doesn't match, which AVFAudio
        // answers with an exception Swift can't catch.
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let wanted = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw VisorDictationRefused("There's no microphone to listen with.")
        }
        // The bus's own format (nil): the converter is made from the buffers as they come.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: Self.tap(wanted: wanted, heard: heard, level: level))
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    func stop() {
        guard let ended = engine else { return }
        engine = nil
        ended.inputNode.removeTap(onBus: 0)
        ended.stop()
    }

    /// The tap's block, built outside the actor: AVAudioEngine calls it on
    /// its own audio thread.
    nonisolated private static func tap(wanted: AVAudioFormat, heard: @escaping @Sendable ([Float]) -> Void,
                                        level: @escaping @MainActor @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        // Made from the first buffer's format, and again if it changes; the
        // block is called on one audio thread, a buffer at a time.
        var converter: AVAudioConverter?
        return { buffer, _ in
            let given = buffer.format
            if converter?.inputFormat != given { converter = AVAudioConverter(from: given, to: wanted) }
            guard let converter, given.sampleRate > 0 else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / given.sampleRate) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: capacity) else { return }
            var handed = false
            var problem: NSError?
            converter.convert(to: converted, error: &problem) { _, status in
                if handed {
                    status.pointee = .noDataNow
                    return nil
                }
                handed = true
                status.pointee = .haveData
                return buffer
            }
            guard problem == nil, let channel = converted.floatChannelData?[0], converted.frameLength > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
            heard(samples)
            let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
            let loudness = min(1, Double(power.squareRoot()) * 8)
            Task { @MainActor in level(loudness) }
        }
    }
}

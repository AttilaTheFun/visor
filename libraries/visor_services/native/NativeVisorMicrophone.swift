// The microphone on Apple's devices, for voice input (docs/voice-input.md):
// an audio engine tap, its buffers converted to 16 kHz mono floats as they
// come, and their loudness for the composer's meter. On a phone the audio
// session is taken for recording while listening and given back after; a Mac
// has no session.

import AVFoundation

@MainActor
public final class NativeVisorMicrophone: VisorMicrophone {
    private var engine: AVAudioEngine?

    public init() {}

    public func start(heard: @escaping @Sendable ([Float]) -> Void, level: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        stop()
        guard await Self.microphoneAuthorized() else { throw VisorDictationRefused("The microphone is not allowed for Visor: allow it in System Settings › Privacy & Security › Microphone.") }
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        engine = try Self.begin(heard: heard, level: level)
    }

    /// The engine and its tap. Outside the main actor: the tap is called on
    /// the audio thread.
    nonisolated private static func begin(heard: @escaping @Sendable ([Float]) -> Void,
                                          level: @escaping @MainActor @Sendable (Double) -> Void) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let given = input.outputFormat(forBus: 0)
        guard given.sampleRate > 0,
              let wanted = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: given, to: wanted) else {
            throw VisorDictationRefused("There's no microphone to listen with.")
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: given) { buffer, _ in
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
        engine.prepare()
        try engine.start()
        return engine
    }

    public func stop() {
        guard let ended = engine else { return }
        engine = nil
        ended.inputNode.removeTap(onBus: 0)
        ended.stop()
        #if !os(macOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private static func microphoneAuthorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await withCheckedContinuation { Self.askForMicrophone($0) }
        default: return false
        }
    }

    /// Asks for the microphone outside the main actor, its answer handed to
    /// `continuation`: the system answers on a queue of its own (TCC's), and
    /// the async form awaited in this main-actor class left the main thread's
    /// executor broken once the person answered (a Mac VM, 15 Dec 2026: every
    /// later MainActor.assumeIsolated crashed), as the Speech framework's
    /// handler trapped in 0.29. Built in a nonisolated synchronous function,
    /// as a system callback is here.
    nonisolated private static func askForMicrophone(_ continuation: CheckedContinuation<Bool, Never>) {
        AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
    }
}

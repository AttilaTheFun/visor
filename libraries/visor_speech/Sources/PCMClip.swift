// A clip as whisper reads it: 16 kHz mono samples, -1…1, from what a
// microphone or a file gives (16-bit PCM, or floats at another rate).

import Foundation

public enum PCMClip {
    /// 16-bit little-endian PCM as samples.
    public static func samples(int16 data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 }
        }
    }

    /// `samples` at `rate`, mono, as 16 kHz: linear interpolation, enough for speech.
    public static func resampled(_ samples: [Float], from rate: Int) -> [Float] {
        let target = WhisperTranscriber.sampleRate
        guard rate != target, rate > 0, samples.count > 1 else { return samples }
        let count = Int((Double(samples.count) * Double(target) / Double(rate)).rounded(.down))
        let step = Double(rate) / Double(target)
        return (0..<count).map { index in
            let position = Double(index) * step
            let low = min(Int(position), samples.count - 1)
            let high = min(low + 1, samples.count - 1)
            let fraction = Float(position - Double(low))
            return samples[low] + (samples[high] - samples[low]) * fraction
        }
    }

    /// A WAV file's 16-bit mono PCM samples (its `data` chunk), or nil.
    public static func samples(wav data: Data) -> [Float]? {
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(decoding: data[offset..<offset + 4], as: UTF8.self)
            let size = data[offset + 4..<offset + 8].withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            if id == "data" {
                let end = min(data.count, offset + 8 + size)
                return samples(int16: Data(data[offset + 8..<end]))
            }
            offset += 8 + size + (size & 1)
        }
        return nil
    }
}

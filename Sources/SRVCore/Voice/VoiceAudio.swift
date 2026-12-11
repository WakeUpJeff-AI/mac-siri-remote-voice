//
//  VoiceAudio.swift
//
//  Pure audio helpers for the voice pipeline: frame-sequence gap handling (from the terminal
//  demo's Utterance), a 0…1 level meter, and the 16-bit PCM WAV writer.
//
import Foundation

/// The remote numbers its voice frames +1 each. A repeated number is a duplicate, a short gap
/// (≤ `maxConcealedGap` frames) is filled with packet-loss concealment, a bigger jump (a new
/// hold restarts at zero) is just a discontinuity.
struct VoiceSequenceTracker {
    enum Step: Equatable {
        case duplicate
        /// Conceal `missing` frames, then decode this one.
        case decode(concealBefore: Int)
    }

    static let maxConcealedGap = 10
    private var previous: UInt16?

    mutating func next(_ sequence: UInt16) -> Step {
        defer { previous = sequence }
        guard let previous else { return .decode(concealBefore: 0) }
        let distance = Int(sequence &- previous)
        if distance == 0 { return .duplicate }
        if distance > 1 && distance <= Self.maxConcealedGap + 1 { return .decode(concealBefore: distance - 1) }
        return .decode(concealBefore: 0)
    }
}

enum AudioLevel {
    /// RMS of the samples mapped from −50…0 dBFS to 0…1.
    static func level(of samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for s in samples { let x = Double(s) / 32768; sum += x * x }
        let rms = (sum / Double(samples.count)).squareRoot()
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return Float(min(1, max(0, (db + 50) / 50)))
    }
}

/// Minimal little-endian 16-bit mono PCM WAV serializer.
enum WavWriter {
    static func data(_ samples: [Int16], sampleRate: Int32) -> Data {
        let bytesPerSample = 2, channels = 1
        let dataBytes = samples.count * bytesPerSample
        let byteRate = Int(sampleRate) * channels * bytesPerSample
        var d = Data()
        d.reserveCapacity(44 + dataBytes)
        func str(_ s: String) { d.append(contentsOf: s.utf8) }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        str("RIFF"); u32(UInt32(36 + dataBytes)); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate)); u32(UInt32(byteRate))
        u16(UInt16(channels * bytesPerSample)); u16(16)
        str("data"); u32(UInt32(dataBytes))
        for s in samples { u16(UInt16(bitPattern: s)) }
        return d
    }
}

/// Reconnect delays for the helper socket: `initial`, doubling per failure, capped at `maximum`.
struct ReconnectBackoff {
    var initial: TimeInterval = 2
    var maximum: TimeInterval = 30
    private(set) var current: TimeInterval?

    /// The delay before the next attempt; each call doubles the following one.
    mutating func next() -> TimeInterval {
        let delay = current.map { min(maximum, $0 * 2) } ?? initial
        current = delay
        return delay
    }

    mutating func reset() { current = nil }
}

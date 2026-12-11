//
//  OpusVoiceDecoder.swift — the remote's mic frames (Opus CELT wideband, 20 ms, TOC 0xB8) to PCM.
//
//  Adapted from OpusVoiceDecoder.swift of "Siri Remote for Vibe Coding" (GPL-3.0-or-later, see
//  NOTICE): same decoder calls, 16 kHz output instead of 48 kHz. Decode-only; libopus (BSD) is
//  linked statically by build.sh and imported through Sources/App/Bridging.h.
//
import Foundation

final class OpusVoiceDecoder {
    let sampleRate: Int32
    /// 20 ms of audio at `sampleRate` (the remote's frame length).
    var frameSamples: Int32 { sampleRate / 50 }
    /// Every decode buffer holds 120 ms so a merged or oversized packet can never overrun.
    private var maxFrameSamples: Int32 { sampleRate * 120 / 1000 }
    private let decoder: OpaquePointer

    init?(sampleRate: Int32 = 16_000) {
        var err: Int32 = 0
        guard let d = opus_decoder_create(sampleRate, 1, &err), err == OPUS_OK else { return nil }
        decoder = d
        self.sampleRate = sampleRate
    }

    deinit { opus_decoder_destroy(decoder) }

    /// One Opus packet → mono Int16 PCM, or nil for a corrupt packet.
    func decode(_ packet: Data) -> [Int16]? {
        guard !packet.isEmpty, packet.count <= Int(Int32.max) else { return nil }
        var pcm = [Int16](repeating: 0, count: Int(maxFrameSamples))
        let capacity = maxFrameSamples
        let n = packet.withUnsafeBytes { raw -> Int32 in
            pcm.withUnsafeMutableBufferPointer { out in
                opus_decode(decoder, raw.bindMemory(to: UInt8.self).baseAddress, Int32(packet.count),
                            out.baseAddress!, capacity, 0)   // buffer is never empty
            }
        }
        guard n > 0 else { return nil }
        pcm.removeLast(pcm.count - Int(n))
        return pcm
    }

    /// Packet-loss concealment for one missing frame.
    func conceal() -> [Int16] {
        var pcm = [Int16](repeating: 0, count: Int(frameSamples))
        let count = frameSamples
        let n = pcm.withUnsafeMutableBufferPointer { out in
            opus_decode(decoder, nil, 0, out.baseAddress!, count, 0)
        }
        guard n > 0 else { return [] }
        pcm.removeLast(pcm.count - Int(n))
        return pcm
    }
}

/// The audio of one hold, decoded incrementally as frames arrive.
final class VoiceUtterance {
    static let sampleRate: Int32 = 16_000

    private let decoder: OpusVoiceDecoder
    private var tracker = VoiceSequenceTracker()
    private(set) var pcm: [Int16] = []
    private(set) var decoded = 0
    private(set) var concealed = 0
    private(set) var errors = 0

    init?() {
        guard let decoder = OpusVoiceDecoder(sampleRate: Self.sampleRate) else { return nil }
        self.decoder = decoder
    }

    var seconds: Double { Double(pcm.count) / Double(Self.sampleRate) }

    /// Decodes one frame and returns its 0…1 level (nil for a duplicate / corrupt frame).
    @discardableResult
    func append(sequence: UInt16, opus: Data) -> Float? {
        switch tracker.next(sequence) {
        case .duplicate:
            return nil
        case .decode(let missing):
            for _ in 0..<missing { pcm += decoder.conceal(); concealed += 1 }
            guard let samples = decoder.decode(opus) else { errors += 1; return nil }
            pcm += samples
            decoded += 1
            return AudioLevel.level(of: samples)
        }
    }
}

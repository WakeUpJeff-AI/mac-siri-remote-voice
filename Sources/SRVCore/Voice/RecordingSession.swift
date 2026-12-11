//
//  RecordingSession.swift
//
//  The timing rules of one Siri hold, without audio or UI (clock injected, so it is testable):
//  - frames are accepted while held, and after release until none has arrived for `grace`,
//  - if no frame arrives within `noAudioTimeout` of the press, report it once,
//  - the remote stops streaming at ~60 s: if frames stop for `stallTimeout` while still held,
//    finish automatically (`.streamStopped`),
//  - recordings shorter than `minimumSeconds` are discarded (a Siri double-press makes those).
//
import Foundation

struct RecordingSession {
    struct Timing: Equatable {
        var grace: TimeInterval = 0.35
        var noAudioTimeout: TimeInterval = 1.5
        var stallTimeout: TimeInterval = 1.0
        /// The remote's own streaming cap.
        var remoteLimit: TimeInterval = 60
        /// A stall after this much recording is taken to be the remote's cap (not a dropout).
        var limitStallThreshold: TimeInterval = 55
        /// Safety net in case frames keep coming after the cap (or the release is lost).
        var hardLimit: TimeInterval = 65
        var minimumSeconds: TimeInterval = 0.3
    }

    enum FinishReason: Equatable {
        /// Siri released and the grace period has passed.
        case released
        /// Frames stopped while Siri was still held. `atLimit` = it was the remote's 60 s cap.
        case streamStopped(atLimit: Bool)
        /// Held past `hardLimit`.
        case hardLimit
    }

    enum Event: Equatable {
        /// No frame within `noAudioTimeout` of the press (reported once).
        case noAudio
        case finish(FinishReason)
    }

    let timing: Timing
    let startedAt: TimeInterval
    private(set) var releasedAt: TimeInterval?
    private(set) var firstFrameAt: TimeInterval?
    private(set) var lastFrameAt: TimeInterval?
    private(set) var frameCount = 0
    private(set) var finished: FinishReason?
    private var reportedNoAudio = false

    init(startedAt: TimeInterval, timing: Timing = Timing()) {
        self.startedAt = startedAt
        self.timing = timing
    }

    var isHeld: Bool { releasedAt == nil && finished == nil }

    func elapsed(at now: TimeInterval) -> TimeInterval { max(0, now - startedAt) }

    /// Whether a frame arriving now belongs to this recording.
    func acceptsFrame(at now: TimeInterval) -> Bool {
        guard finished == nil else { return false }
        guard let releasedAt else { return true }
        // Frames still in the PacketLogger → helper → socket pipeline keep arriving after the
        // release; keep taking them until the stream has been quiet for `grace`.
        return now - max(releasedAt, lastFrameAt ?? releasedAt) <= timing.grace
    }

    /// Records a frame. Returns false (and ignores it) if the session no longer takes frames.
    @discardableResult
    mutating func frameArrived(at now: TimeInterval) -> Bool {
        guard acceptsFrame(at: now) else { return false }
        if firstFrameAt == nil { firstFrameAt = now }
        lastFrameAt = now
        frameCount += 1
        return true
    }

    mutating func release(at now: TimeInterval) {
        guard releasedAt == nil, finished == nil else { return }
        releasedAt = now
    }

    /// Call ~10×/s. Returns at most one event; after `.finish` the session is done.
    mutating func tick(at now: TimeInterval) -> Event? {
        guard finished == nil else { return nil }
        let elapsed = now - startedAt
        if elapsed > timing.hardLimit { return finish(.hardLimit) }
        if let releasedAt {
            if now - max(releasedAt, lastFrameAt ?? releasedAt) > timing.grace { return finish(.released) }
            return nil
        }
        if let lastFrameAt {
            if now - lastFrameAt > timing.stallTimeout {
                return finish(.streamStopped(atLimit: elapsed >= timing.limitStallThreshold))
            }
        } else if !reportedNoAudio, elapsed > timing.noAudioTimeout {
            reportedNoAudio = true
            return .noAudio
        }
        return nil
    }

    private mutating func finish(_ reason: FinishReason) -> Event {
        finished = reason
        return .finish(reason)
    }

    /// Too short to send (seconds of decoded audio).
    func shouldDiscard(audioSeconds: Double) -> Bool { audioSeconds < timing.minimumSeconds }

    /// "还剩 N 秒" once `elapsed` reaches `warnAt` (seconds into the recording), else nil.
    func warningText(at now: TimeInterval, warnAt: Int) -> String? {
        let elapsed = self.elapsed(at: now)
        guard warnAt > 0, elapsed >= Double(warnAt) else { return nil }
        let remaining = max(0, Int((timing.remoteLimit - elapsed).rounded(.up)))
        return "还剩 \(remaining) 秒"
    }
}

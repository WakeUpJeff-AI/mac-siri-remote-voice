//
//  FileChangeWaiter.swift
//
//  Blocks a thread until an open file is written to, extended, deleted or renamed (kqueue
//  EVFILT_VNODE), or a timeout passes. The capture helper uses it to follow PacketLogger's
//  growing `.pklg` without polling: while Bluetooth is quiet the tail thread sleeps in the kernel
//  instead of waking 250 times a second.
//
//  Create it BEFORE the first read: changes that happen between a read that returned 0 and the
//  next `wait` are remembered by the kernel and make that `wait` return at once, so no write is
//  ever missed.
//
import Foundation

final class FileChangeWaiter {
    enum Outcome: Equatable {
        /// The file was written / extended.
        case changed
        /// The file was deleted, renamed or revoked (the capture was stopped or rotated).
        case gone
        case timedOut
    }

    private let queueFD: Int32

    /// Returns nil when the kernel queue can't be set up (the caller then falls back to polling).
    init?(fileDescriptor: Int32) {
        guard fileDescriptor >= 0 else { return nil }
        let kq = kqueue()
        guard kq >= 0 else { return nil }
        var change = kevent(ident: UInt(fileDescriptor),
                            filter: Int16(EVFILT_VNODE),
                            flags: UInt16(EV_ADD | EV_CLEAR),
                            fflags: UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE),
                            data: 0, udata: nil)
        guard kevent(kq, &change, 1, nil, 0, nil) == 0 else {
            close(kq)
            return nil
        }
        queueFD = kq
    }

    deinit { close(queueFD) }

    /// Blocks the calling thread for at most `timeout` seconds.
    func wait(timeout: TimeInterval) -> Outcome {
        var event = kevent()
        let whole = floor(max(0, timeout))
        var limit = timespec(tv_sec: Int(whole), tv_nsec: Int((max(0, timeout) - whole) * 1_000_000_000))
        let n = kevent(queueFD, nil, 0, &event, 1, &limit)
        guard n > 0 else { return .timedOut }       // 0 = timeout, −1 = EINTR or an error
        let gone = UInt32(NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)
        return event.fflags & gone != 0 ? .gone : .changed
    }
}

/// Follows a growing file on the calling thread: reads everything that is there, hands each
/// chunk to `onData`, then sleeps in the kernel until the file changes.
enum FileFollower {
    enum Verdict {
        /// The chunk held what the caller is looking for (voice frames): stay responsive.
        case wanted
        /// Nothing interesting in the chunk (other devices' Bluetooth traffic).
        case unrelated
        case stop
    }

    /// - `hotFor`: after a `.wanted` chunk, later changes are read at once for this long, so a
    ///   recording is never delayed.
    /// - `idleCoalesce`: otherwise a change is read after this short pause, so unrelated traffic
    ///   (a Bluetooth mouse, headphones) costs a few wake-ups per second instead of one per packet.
    ///   Nothing is lost: the bytes stay in the file until they are read.
    /// - `safetyTimeout`: upper bound on one sleep, in case a change notification is ever missed.
    /// Returns when `isCurrent()` is false at end-of-file, `onData` says `.stop`, or reading fails.
    static func follow(fileDescriptor fd: Int32,
                       hotFor: TimeInterval = 1.0,
                       idleCoalesce: TimeInterval = 0.05,
                       safetyTimeout: TimeInterval = 2.0,
                       isCurrent: () -> Bool,
                       onData: (Data) -> Verdict) {
        let waiter = FileChangeWaiter(fileDescriptor: fd)      // before the first read (see above)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var hotUntil: TimeInterval = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                switch onData(Data(bytes: buffer, count: n)) {
                case .stop: return
                case .wanted: hotUntil = ProcessInfo.processInfo.systemUptime + hotFor
                case .unrelated: break
                }
            } else if n == 0 {
                guard isCurrent() else { return }
                guard let waiter else {
                    usleep(4_000)                              // no kernel queue: poll as a fallback
                    continue
                }
                if waiter.wait(timeout: safetyTimeout) == .changed,
                   ProcessInfo.processInfo.systemUptime >= hotUntil, idleCoalesce > 0 {
                    Thread.sleep(forTimeInterval: idleCoalesce)
                }
            } else if errno != EINTR {
                return
            }
        }
    }
}

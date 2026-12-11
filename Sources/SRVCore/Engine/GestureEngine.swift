//
//  GestureEngine.swift
//
//  Turns raw button down/up edges into single / double / long presses, auto-repeat and
//  hold-to-talk. Pure logic with an injected clock so it is fully unit-tested; the app calls
//  `tick` from a ~60 Hz timer while any button is down or a decision is pending.
//
//  Rules:
//  - Hold button (voice): `holdBegan` on down, `holdEnded` on up, no delay. A second quick press
//    (down within `doubleWindow` of a short first press) fires `.double` instead and swallows the hold.
//  - No double/long bound: `.single` fires on down (instant), then repeats while held if `repeats`.
//  - Long bound: `.long` fires once held ≥ `longPress`; releasing earlier gives single/double.
//  - Double bound: the first release waits `doubleWindow`; a second press within it fires `.double`.
//
import Foundation

struct GestureConfig: Equatable {
    var hasDouble = false
    var hasLong = false
    var repeats = false
    var isHold = false
}

enum GestureEvent: Equatable {
    case press(RemoteControl, PressKind)   // fire the binding for this kind
    case repeatPress(RemoteControl)        // auto-repeat of the single binding
    case holdBegan(RemoteControl)
    case holdEnded(RemoteControl)
}

final class GestureEngine {
    static let doubleWindow: TimeInterval = 0.30
    static let longPress: TimeInterval = 0.50
    static let repeatDelay: TimeInterval = 0.40
    static let repeatInterval: TimeInterval = 0.07
    static let shortHold: TimeInterval = 0.30

    private struct State {
        var config: GestureConfig
        var isDown = false
        var downAt: TimeInterval = 0
        var longFired = false
        var firedOnDown = false
        var consumed = false            // second press of a double: ignore its release
        var holding = false
        var nextRepeatAt: TimeInterval?
        var pendingSingleSince: TimeInterval?   // first release, waiting for a possible second press
        var lastHoldRelease: (at: TimeInterval, duration: TimeInterval)?
    }

    private var states: [RemoteControl: State] = [:]

    /// Provided by the app (BindingResolver.gestureConfig). Read at each press start.
    var configFor: (RemoteControl) -> GestureConfig

    init(configFor: @escaping (RemoteControl) -> GestureConfig) {
        self.configFor = configFor
    }

    var needsTicks: Bool {
        states.values.contains { $0.isDown || $0.pendingSingleSince != nil }
    }

    func down(_ control: RemoteControl, at now: TimeInterval) -> [GestureEvent] {
        var s = states[control] ?? State(config: configFor(control))
        guard !s.isDown else { return [] }                 // duplicate edge
        var events: [GestureEvent] = []

        // A pending single from a first press: a second press makes it a double.
        if let since = s.pendingSingleSince {
            s.pendingSingleSince = nil
            if now - since <= Self.doubleWindow {
                s.isDown = true; s.downAt = now; s.consumed = true
                s.longFired = false; s.firedOnDown = false; s.nextRepeatAt = nil
                states[control] = s
                return [.press(control, .double)]
            }
            events.append(.press(control, .single))        // window already over (late tick)
        }

        s.config = configFor(control)
        s.isDown = true
        s.downAt = now
        s.longFired = false
        s.firedOnDown = false
        s.consumed = false
        s.nextRepeatAt = nil

        if s.config.isHold {
            if s.config.hasDouble, let last = s.lastHoldRelease,
               last.duration < Self.shortHold, now - last.at <= Self.doubleWindow {
                s.lastHoldRelease = nil
                s.consumed = true
                events.append(.press(control, .double))
            } else {
                s.holding = true
                events.append(.holdBegan(control))
            }
        } else if !s.config.hasDouble && !s.config.hasLong {
            s.firedOnDown = true
            events.append(.press(control, .single))
            if s.config.repeats { s.nextRepeatAt = now + Self.repeatDelay }
        }
        states[control] = s
        return events
    }

    func up(_ control: RemoteControl, at now: TimeInterval) -> [GestureEvent] {
        guard var s = states[control], s.isDown else { return [] }
        s.isDown = false
        s.nextRepeatAt = nil
        defer { states[control] = s }

        if s.holding {
            s.holding = false
            s.lastHoldRelease = (now, now - s.downAt)
            return [.holdEnded(control)]
        }
        if s.consumed || s.longFired || s.firedOnDown { return [] }
        if s.config.hasDouble {
            s.pendingSingleSince = now
            return []
        }
        return [.press(control, .single)]
    }

    func tick(at now: TimeInterval) -> [GestureEvent] {
        var events: [GestureEvent] = []
        for (control, var s) in states {
            if s.isDown {
                if s.config.hasLong, !s.longFired, !s.consumed, !s.holding, !s.firedOnDown,
                   now - s.downAt >= Self.longPress {
                    s.longFired = true
                    events.append(.press(control, .long))
                }
                if let next = s.nextRepeatAt, now >= next {
                    events.append(.repeatPress(control))
                    s.nextRepeatAt = now + Self.repeatInterval
                }
            } else if let since = s.pendingSingleSince, now - since > Self.doubleWindow {
                s.pendingSingleSince = nil
                events.append(.press(control, .single))
            }
            states[control] = s
        }
        return events
    }

    /// Drop everything (remote disconnected, mode change mid-press). Ends an active hold.
    func reset() -> [GestureEvent] {
        let ended = states.filter { $0.value.holding }.map { GestureEvent.holdEnded($0.key) }
        states.removeAll()
        return ended
    }
}

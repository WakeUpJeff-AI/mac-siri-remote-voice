//
//  TouchLogic.swift
//
//  The pure maths behind the remote's touch surface and the actions that move things on screen:
//  swipe classification, ring-spin stepping and smooth ring scrolling, pointer acceleration,
//  display clamping, window tiling geometry and text chunking for synthetic typing.
//  No AppKit / IOKit, so all of it is unit-tested (Tests/SRVCoreTests/InputTests.swift).
//
//  Touch coordinates are MultitouchSupport's normalized pad space: 0…1 on both axes, centre
//  (0.5, 0.5), y increasing toward the TOP of the pad. Angles are radians, 0 = right, counter-
//  clockwise positive. Tuning values follow upstream Siri-Remote-for-Vibe-Coding
//  (app/TouchHandler.swift @ 4022d8d, GPL-3.0-or-later), from which the curves are adapted.
//
import Foundation
import CoreGraphics

enum TouchMath {
    /// smoothstep(v, lo, hi): 0 below lo, 1 above hi, eased in between.
    static func smoothstep(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        guard hi > lo else { return v < lo ? 0 : 1 }
        let t = min(max((v - lo) / (hi - lo), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

enum PadGeometry {
    /// Distance of a pad point from the centre.
    static func radius(x: Double, y: Double) -> Double {
        let dx = x - 0.5, dy = y - 0.5
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Angle of a pad point around the centre (0 = right, counter-clockwise positive).
    static func angle(x: Double, y: Double) -> Double {
        atan2(y - 0.5, x - 0.5)
    }
}

/// A single-finger flick, decided when the finger lifts.
struct SwipeClassifier {
    /// Straight-line travel must exceed this (normalized pad units).
    var minDistance = 0.35
    /// …within this many seconds.
    var maxDuration = 0.35
    /// The dominant axis must be at least this many times the other one (rejects diagonals).
    var axisRatio = 2.0

    /// `dx`, `dy` = end − start position. Nil when it is not a clean swipe.
    func classify(dx: Double, dy: Double, duration: Double) -> TouchGesture? {
        guard duration >= 0, duration < maxDuration,
              (dx * dx + dy * dy).squareRoot() > minDistance else { return nil }
        let ax = abs(dx), ay = abs(dy)
        if ax >= ay * axisRatio { return dx > 0 ? .swipeRight : .swipeLeft }
        if ay >= ax * axisRatio { return dy > 0 ? .swipeUp : .swipeDown }
        return nil
    }
}

/// Ring spin → discrete steps (`Action.spinSteps`, the app-wheel highlight).
struct SpinStepper {
    let stepRadians: Double
    private var accumulated = 0.0

    /// Steps narrower than 5° are clamped so a typo in settings can't flood actions.
    init(stepDegrees: Double) {
        let degrees = stepDegrees.isFinite ? max(stepDegrees, 5) : 45
        stepRadians = degrees * .pi / 180
    }

    /// Feed one frame of signed rotation (counter-clockwise positive, as CircularScrollDetector
    /// returns it). Returns the whole steps completed: > 0 clockwise, < 0 counter-clockwise.
    mutating func feed(_ radians: Double) -> Int {
        guard radians.isFinite else { return 0 }
        accumulated += radians
        var clockwise = 0
        while accumulated <= -stepRadians { accumulated += stepRadians; clockwise += 1 }
        while accumulated >= stepRadians { accumulated -= stepRadians; clockwise -= 1 }
        return clockwise
    }

    mutating func reset() { accumulated = 0 }
}

/// Ring spin → smooth pixel scrolling with velocity gain and easing (upstream's iPod wheel).
/// Total scroll follows total (gained) rotation; each frame eases toward it, carrying sub-pixel
/// remainders so a steady spin scrolls evenly.
struct RingScrollIntegrator {
    var config: CircularScrollConfig
    private var rotationTotal = 0.0
    private var emitted = 0.0
    private var remainder = 0.0

    init(config: CircularScrollConfig = .default) { self.config = config }

    mutating func reset() {
        rotationTotal = 0
        emitted = 0
        remainder = 0
    }

    /// One frame of rotation (counter-clockwise positive) → whole wheel pixels for this frame.
    /// The sign is CGEvent's wheel1 convention: clockwise (negative radians) gives negative =
    /// scroll down, like turning an iPod wheel clockwise moves down a list. `speed` multiplies.
    mutating func feed(_ radians: Double, speed: Double = 1) -> Int {
        guard radians.isFinite, speed.isFinite else { return 0 }
        var t = TouchMath.smoothstep(abs(radians), config.accelLowSpeed, config.accelHighSpeed)
        if config.accelCurve != 1, t > 0 { t = pow(t, config.accelCurve) }
        let gain = config.accelMin + (config.accelMax - config.accelMin) * t
        rotationTotal += radians * gain
        let target = rotationTotal * config.pixelsPerRadian * speed
        let step = (target - emitted) * config.scrollEase
        emitted += step
        remainder += step
        let whole = remainder.rounded(.towardZero)
        remainder -= whole
        return Int(max(min(whole, 10_000), -10_000))
    }
}

/// Mouse-mode pointer motion: jitter deadzone + velocity-based acceleration.
struct PointerAcceleration {
    /// Per-frame movement below this (normalized) is ignored so a resting finger doesn't drift.
    var deadzone = 0.006
    var accelMin = 0.4
    var accelMax = 2.6
    var accelLowSpeed = 0.008
    var accelHighSpeed = 0.06
    var accelCurve = 1.0
    /// Screen pixels per normalized pad unit at gain 1.
    var scale = 500.0
    /// User setting (AppSettings.pointerSpeed), clamped to a sane range.
    var speed = 1.0

    func isBelowDeadzone(dx: Double, dy: Double) -> Bool {
        (dx * dx + dy * dy).squareRoot() < deadzone
    }

    /// Pad delta (y up) → screen delta in pixels (y down, Quartz global coordinates).
    func screenDelta(dx: Double, dy: Double) -> (dx: Double, dy: Double) {
        let v = (dx * dx + dy * dy).squareRoot()
        var t = TouchMath.smoothstep(v, accelLowSpeed, accelHighSpeed)
        if accelCurve != 1, t > 0 { t = pow(t, accelCurve) }
        let gain = (accelMin + (accelMax - accelMin) * t) * min(max(speed, 0.1), 5)
        return (dx * scale * gain, -dy * scale * gain)
    }
}

/// Accumulates fractional pixel deltas into whole-pixel steps.
struct SubPixelAccumulator {
    private var x = 0.0, y = 0.0

    mutating func reset() { x = 0; y = 0 }

    mutating func add(dx: Double, dy: Double) -> (dx: Int, dy: Int) {
        guard dx.isFinite, dy.isFinite else { return (0, 0) }
        x += dx
        y += dy
        let wx = x.rounded(.towardZero), wy = y.rounded(.towardZero)
        x -= wx
        y -= wy
        return (Int(max(min(wx, 10_000), -10_000)), Int(max(min(wy, 10_000), -10_000)))
    }
}

enum DisplayClamp {
    /// Keep a pointer target on a real display. A target already on some display is kept (that's
    /// how the pointer crosses between monitors); otherwise it is clamped into the display the
    /// pointer is on now (or the nearest one). Rects are Quartz global, top-left origin.
    static func clamp(_ target: CGPoint, from current: CGPoint, displays: [CGRect]) -> CGPoint {
        guard !displays.isEmpty else { return target }
        if displays.contains(where: { $0.contains(target) }) { return target }
        let home = displays.first(where: { $0.contains(current) }) ?? displays.min {
            hypot(current.x - $0.midX, current.y - $0.midY) < hypot(current.x - $1.midX, current.y - $1.midY)
        }
        guard let r = home else { return target }
        // maxX / maxY are exclusive.
        return CGPoint(x: min(max(target.x, r.minX), r.maxX - 1),
                       y: min(max(target.y, r.minY), r.maxY - 1))
    }
}

/// Window tiling in Accessibility (top-left origin) coordinates.
enum WindowGeometry {
    /// Cocoa screen rect (bottom-left origin, relative to the primary screen) → AX global rect.
    static func axRect(fromCocoa r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Target frame for a tiling action, or nil for actions that are not geometric.
    static func frame(for action: WindowAction, window: CGRect, visible: CGRect) -> CGRect? {
        let v = visible.integral
        switch action {
        case .leftHalf:
            return CGRect(x: v.minX, y: v.minY, width: (v.width / 2).rounded(.down), height: v.height)
        case .rightHalf:
            let w = (v.width / 2).rounded(.down)
            return CGRect(x: v.maxX - w, y: v.minY, width: w, height: v.height)
        case .maximize:
            return v
        case .center:
            let w = min(window.width, v.width), h = min(window.height, v.height)
            return CGRect(x: (v.midX - w / 2).rounded(), y: (v.midY - h / 2).rounded(), width: w, height: h)
        case .minimize, .close, .toggleFullScreen:
            return nil
        }
    }

    /// The visible frame (AX coordinates) holding most of the window: the one containing its
    /// centre, else the first.
    static func screen(for window: CGRect, among visibles: [CGRect]) -> CGRect? {
        let c = CGPoint(x: window.midX, y: window.midY)
        return visibles.first(where: { $0.contains(c) }) ?? visibles.first
    }
}

enum TextChunker {
    /// Split text for CGEvent keyboardSetUnicodeString, which only takes short strings. Chunks
    /// hold at most `maxUTF16` UTF-16 units and never split a character (emoji, CJK, combining
    /// marks stay whole). A single character longer than the limit gets its own chunk.
    static func chunks(_ text: String, maxUTF16: Int = 20) -> [[UInt16]] {
        var result: [[UInt16]] = []
        var current: [UInt16] = []
        for ch in text {
            let units = Array(String(ch).utf16)
            if !current.isEmpty && current.count + units.count > maxUTF16 {
                result.append(current)
                current = []
            }
            current += units
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// App-wheel input mapping (pure part of the wheel routing).
enum WheelInput: Equatable {
    case move(Int)
    case confirm
    case close

    /// What a button press does while the wheel is open; nil = not a wheel button.
    static func forControl(_ c: RemoteControl) -> WheelInput? {
        switch c {
        case .ringLeft, .ringUp: return .move(-1)
        case .ringRight, .ringDown: return .move(1)
        case .select: return .confirm
        case .back, .tv: return .close
        default: return nil
        }
    }
}

/// Bounded macro expansion check: max nesting depth and length.
enum MacroLimits {
    static let maxDepth = 3
    static let maxSteps = 50
    static let stepDelay: TimeInterval = 0.08
}

/// What a one-finger contact is for, decided once by its dominant axis early in the stroke:
/// vertical → it scrolls (like a Mac trackpad), otherwise it may become a left / right swipe.
enum ContactIntent: Equatable {
    case undecided
    case scroll
    case horizontal
}

struct DragAxisLock {
    /// Movement from the landing point (normalized, ≈ 1.2 mm) after which the axis is decided.
    /// Large enough that landing jitter or an arcing thumb doesn't lock a swipe into a scroll.
    static let defaultDecideDistance = 0.045
    /// Vertical wins when |dy| > |dx| × this.
    static let defaultVerticalBias = 1.2

    var decideDistance = DragAxisLock.defaultDecideDistance
    var verticalBias = DragAxisLock.defaultVerticalBias
    private(set) var intent = ContactIntent.undecided

    mutating func reset() { intent = .undecided }

    /// Feed the total movement since the finger landed; returns the (possibly just decided) intent.
    mutating func feed(totalDx dx: Double, totalDy dy: Double) -> ContactIntent {
        guard intent == .undecided, dx.isFinite, dy.isFinite,
              (dx * dx + dy * dy).squareRoot() >= decideDistance else { return intent }
        intent = abs(dy) > abs(dx) * verticalBias ? .scroll : .horizontal
        return intent
    }
}

/// One-finger drag → scroll pixels, direct like a trackpad: no start threshold, no easing.
/// A tiny per-frame deadzone (the caller keeps its anchor, so slow motion still accumulates) and
/// a mild velocity gain so a quick flick covers more of a long page. The gain uses finger speed
/// (units / second), so it doesn't depend on the pad's frame rate.
struct DragScroller {
    /// Tuning (hardware): wheel pixels per normalized unit of travel at gain 1 (pad ≈ 28 mm tall,
    /// so ≈ 12 px / mm). Was 600 / gain 1.6 before v2.1.1 — too fast even at the slider minimum.
    static let defaultPixelsPerUnit = 340.0
    static let defaultGainMax = 1.35
    /// Finger speeds (normalized units per second) between which the gain ramps 1 → gainMax.
    static let defaultGainLowSpeed = 0.7
    static let defaultGainHighSpeed = 3.5

    var pixelsPerUnit = DragScroller.defaultPixelsPerUnit
    var deadzone = 0.0015
    var gainMax = DragScroller.defaultGainMax
    var gainLowSpeed = DragScroller.defaultGainLowSpeed
    var gainHighSpeed = DragScroller.defaultGainHighSpeed
    /// Settings: flip the direction (AppSettings.naturalScroll off).
    var invert = false
    /// Settings: AppSettings.dragScrollSpeed (1 = normal), clamped to a sane range.
    var speed = 1.0 {
        didSet { if !speed.isFinite || speed <= 0 { speed = 1 } else { speed = min(max(speed, 0.1), 5) } }
    }
    private var accumulator = SubPixelAccumulator()

    mutating func reset() { accumulator.reset() }

    func isBelowDeadzone(_ dy: Double) -> Bool { abs(dy) < deadzone }

    /// Vertical finger motion `dy` (pad y up) over `dt` seconds → whole wheel1 pixels.
    /// `dt` ≤ 0 / unknown means gain 1 (used for the backlog when the axis is first decided).
    /// Natural direction, as on a Mac trackpad: finger up moves the content up, i.e. scrolls down
    /// (negative wheel1).
    mutating func feed(dy: Double, dt: Double = 0) -> Int {
        guard dy.isFinite else { return 0 }
        var gain = 1.0
        if dt.isFinite, dt > 0 {
            let t = TouchMath.smoothstep(abs(dy) / dt, gainLowSpeed, gainHighSpeed)
            gain = 1 + (gainMax - 1) * t
        }
        let pixels = -dy * pixelsPerUnit * speed * gain * (invert ? -1 : 1)
        return accumulator.add(dx: 0, dy: pixels).dy
    }
}

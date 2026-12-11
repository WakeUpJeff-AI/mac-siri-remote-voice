import XCTest
import CoreGraphics
@testable import SRVCore

final class SwipeClassifierTests: XCTestCase {
    let c = SwipeClassifier()

    func testCleanSwipesInAllDirections() {
        XCTAssertEqual(c.classify(dx: 0.5, dy: 0.05, duration: 0.2), .swipeRight)
        XCTAssertEqual(c.classify(dx: -0.5, dy: 0.1, duration: 0.2), .swipeLeft)
        XCTAssertEqual(c.classify(dx: 0.02, dy: 0.5, duration: 0.2), .swipeUp)   // y up on the pad
        XCTAssertEqual(c.classify(dx: -0.1, dy: -0.45, duration: 0.2), .swipeDown)
    }

    func testTooSlowTooShortOrDiagonalIsNotASwipe() {
        XCTAssertNil(c.classify(dx: 0.5, dy: 0, duration: 0.35))     // not < 0.35 s
        XCTAssertNil(c.classify(dx: 0.3, dy: 0, duration: 0.1))      // distance ≤ 0.35
        XCTAssertNil(c.classify(dx: 0.4, dy: 0.3, duration: 0.1))    // ratio < 2
        XCTAssertNil(c.classify(dx: 0.5, dy: 0, duration: -1))
    }

    func testAxisRatioBoundaryIsInclusive() {
        XCTAssertEqual(c.classify(dx: 0.4, dy: 0.2, duration: 0.1), .swipeRight)
    }
}

final class SpinStepperTests: XCTestCase {
    private let deg = Double.pi / 180

    func testClockwiseIsPositive() {
        var s = SpinStepper(stepDegrees: 45)
        XCTAssertEqual(s.feed(-30 * deg), 0)
        XCTAssertEqual(s.feed(-20 * deg), 1)      // 50° clockwise → one step, 5° left over
        XCTAssertEqual(s.feed(-45 * deg), 1)      // 50° again → one more, 5° left
        XCTAssertEqual(s.feed(-100 * deg), 2)
    }

    func testCounterClockwiseIsNegativeAndReversalCancels() {
        var s = SpinStepper(stepDegrees: 30)
        XCTAssertEqual(s.feed(20 * deg), 0)
        XCTAssertEqual(s.feed(-20 * deg), 0)      // back to zero, nothing fired
        XCTAssertEqual(s.feed(65 * deg), -2)
        s.reset()
        XCTAssertEqual(s.feed(25 * deg), 0)
    }

    func testTinyAndInvalidStepSizesAreClamped() {
        var s = SpinStepper(stepDegrees: 0.1)
        XCTAssertEqual(s.stepRadians, 5 * deg, accuracy: 1e-9)
        XCTAssertEqual(s.feed(-.pi), 36)
        XCTAssertEqual(SpinStepper(stepDegrees: .nan).stepRadians, 45 * deg, accuracy: 1e-9)
        XCTAssertEqual(s.feed(.infinity), 0)
    }
}

final class RingScrollIntegratorTests: XCTestCase {
    func testClockwiseScrollsDownAndTotalsFollowRotation() {
        var cfg = CircularScrollConfig.default
        cfg.accelMin = 1; cfg.accelMax = 1; cfg.scrollEase = 1
        var r = RingScrollIntegrator(config: cfg)
        var total = 0
        for _ in 0..<10 { total += r.feed(-0.1) }       // 1 rad clockwise
        XCTAssertEqual(Double(total), -75, accuracy: 1)                    // 75 px/rad, negative = scroll down
        r.reset()
        XCTAssertEqual(r.feed(0.5, speed: 2), 75)
    }

    func testEasingLagsButCatchesUp() {
        var cfg = CircularScrollConfig.default   // ease 0.3
        cfg.accelMin = 1; cfg.accelMax = 1
        var r = RingScrollIntegrator(config: cfg)
        let first = r.feed(0.05)
        var total = first
        for _ in 0..<60 { total += r.feed(0) }
        XCTAssertLessThan(abs(first), abs(total))
        XCTAssertEqual(Double(total), 0.05 * 75, accuracy: 1.5)
    }

    func testFastSpinGetsMoreGain() {
        var slow = RingScrollIntegrator(config: .default)
        var fast = RingScrollIntegrator(config: .default)
        var a = 0, b = 0
        for _ in 0..<100 { a += slow.feed(0.005) }
        for _ in 0..<5 { b += fast.feed(0.1) }
        for _ in 0..<60 { a += slow.feed(0); b += fast.feed(0) }
        // Same 0.5 rad of rotation; the fast spin scrolls ~2.5× further.
        XCTAssertGreaterThan(Double(b), Double(a) * 2)
    }

    func testGarbageInputIsIgnored() {
        var r = RingScrollIntegrator()
        XCTAssertEqual(r.feed(.nan), 0)
        XCTAssertEqual(r.feed(1, speed: .infinity), 0)
    }
}

final class PointerTests: XCTestCase {
    func testDeadzone() {
        let p = PointerAcceleration()
        XCTAssertTrue(p.isBelowDeadzone(dx: 0.003, dy: 0.003))
        XCTAssertFalse(p.isBelowDeadzone(dx: 0.01, dy: 0))
    }

    func testSlowIsPreciseFastIsAcceleratedAndYIsFlipped() {
        let p = PointerAcceleration()
        let slow = p.screenDelta(dx: 0.005, dy: 0)
        XCTAssertEqual(slow.dx, 0.005 * 500 * 0.4, accuracy: 1e-9)
        let fast = p.screenDelta(dx: 0, dy: 0.1)
        XCTAssertEqual(fast.dy, -0.1 * 500 * 2.6, accuracy: 1e-9)   // pad up = screen up (−y)
    }

    func testSpeedSettingScalesAndIsClamped() {
        var p = PointerAcceleration()
        p.speed = 2
        XCTAssertEqual(p.screenDelta(dx: 0.005, dy: 0).dx, 0.005 * 500 * 0.8, accuracy: 1e-9)
        p.speed = 1000
        XCTAssertEqual(p.screenDelta(dx: 0.005, dy: 0).dx, 0.005 * 500 * 0.4 * 5, accuracy: 1e-9)
    }

    func testSubPixelAccumulator() {
        var a = SubPixelAccumulator()
        XCTAssertEqual(a.add(dx: 0.4, dy: -0.6).dx, 0)
        let second = a.add(dx: 0.7, dy: -0.6)
        XCTAssertEqual(second.dx, 1)
        XCTAssertEqual(second.dy, -1)
        a.reset()
        XCTAssertEqual(a.add(dx: 0.5, dy: 0).dx, 0)
        XCTAssertEqual(a.add(dx: .nan, dy: 0).dx, 0)
    }

    func testDisplayClamp() {
        let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let right = CGRect(x: 1000, y: 0, width: 500, height: 400)
        let displays = [main, right]
        // On a display: untouched (crossing to the second monitor works).
        XCTAssertEqual(DisplayClamp.clamp(CGPoint(x: 1200, y: 100), from: CGPoint(x: 990, y: 100), displays: displays),
                       CGPoint(x: 1200, y: 100))
        // Off every display: clamped into the current one.
        XCTAssertEqual(DisplayClamp.clamp(CGPoint(x: -50, y: 900), from: CGPoint(x: 10, y: 790), displays: displays),
                       CGPoint(x: 0, y: 799))
        XCTAssertEqual(DisplayClamp.clamp(CGPoint(x: 1200, y: 600), from: CGPoint(x: 1200, y: 390), displays: displays),
                       CGPoint(x: 1200, y: 399))
        XCTAssertEqual(DisplayClamp.clamp(CGPoint(x: 5, y: 5), from: .zero, displays: []), CGPoint(x: 5, y: 5))
    }
}

final class GeometryTests: XCTestCase {
    func testPadGeometry() {
        XCTAssertEqual(PadGeometry.radius(x: 0.5, y: 0.9), 0.4, accuracy: 1e-9)
        XCTAssertEqual(PadGeometry.angle(x: 0.9, y: 0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(PadGeometry.angle(x: 0.5, y: 0.9), .pi / 2, accuracy: 1e-9)   // top = +90°
    }

    func testCocoaToAX() {
        // Primary 1440×900; a screen above it at cocoa y 900.
        XCTAssertEqual(WindowGeometry.axRect(fromCocoa: CGRect(x: 0, y: 0, width: 1440, height: 875), primaryHeight: 900),
                       CGRect(x: 0, y: 25, width: 1440, height: 875))
        XCTAssertEqual(WindowGeometry.axRect(fromCocoa: CGRect(x: 0, y: 900, width: 1920, height: 1080), primaryHeight: 900),
                       CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    }

    func testTilingFrames() {
        let visible = CGRect(x: 0, y: 25, width: 1441, height: 875)
        let window = CGRect(x: 100, y: 100, width: 800, height: 2000)
        XCTAssertEqual(WindowGeometry.frame(for: .leftHalf, window: window, visible: visible),
                       CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertEqual(WindowGeometry.frame(for: .rightHalf, window: window, visible: visible),
                       CGRect(x: 721, y: 25, width: 720, height: 875))
        XCTAssertEqual(WindowGeometry.frame(for: .maximize, window: window, visible: visible), visible)
        XCTAssertEqual(WindowGeometry.frame(for: .center, window: window, visible: visible),
                       CGRect(x: 321, y: 25, width: 800, height: 875))   // too tall → clamped
        XCTAssertNil(WindowGeometry.frame(for: .minimize, window: window, visible: visible))
    }

    func testScreenChoice() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = CGRect(x: 100, y: 0, width: 100, height: 100)
        XCTAssertEqual(WindowGeometry.screen(for: CGRect(x: 120, y: 10, width: 50, height: 50), among: [a, b]), b)
        XCTAssertEqual(WindowGeometry.screen(for: CGRect(x: 500, y: 500, width: 5, height: 5), among: [a, b]), a)
        XCTAssertNil(WindowGeometry.screen(for: .zero, among: []))
    }
}

final class TextChunkerTests: XCTestCase {
    func testChunksRespectLimitAndNeverSplitCharacters() {
        let text = "你好👍🏽world/compact" + String(repeating: "é", count: 30)
        let chunks = TextChunker.chunks(text, maxUTF16: 20)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 20 })
        XCTAssertEqual(String(decoding: chunks.joined(), as: UTF16.self), text)
        for c in chunks { XCTAssertNotNil(String(utf16CodeUnits: c, count: c.count)) }
        // Each chunk decodes to whole characters.
        XCTAssertEqual(chunks.map { String(decoding: $0, as: UTF16.self) }.joined(), text)
    }

    func testEmptyAndShort() {
        XCTAssertEqual(TextChunker.chunks(""), [])
        XCTAssertEqual(TextChunker.chunks("/clear"), [Array("/clear".utf16)])
    }
}

final class WheelInputTests: XCTestCase {
    func testMapping() {
        XCTAssertEqual(WheelInput.forControl(.ringLeft), .move(-1))
        XCTAssertEqual(WheelInput.forControl(.ringUp), .move(-1))
        XCTAssertEqual(WheelInput.forControl(.ringRight), .move(1))
        XCTAssertEqual(WheelInput.forControl(.ringDown), .move(1))
        XCTAssertEqual(WheelInput.forControl(.select), .confirm)
        XCTAssertEqual(WheelInput.forControl(.back), .close)
        XCTAssertEqual(WheelInput.forControl(.tv), .close)
        XCTAssertNil(WheelInput.forControl(.siri))
        XCTAssertNil(WheelInput.forControl(.volumeUp))
    }
}

final class DragScrollTests: XCTestCase {
    func testAxisLockDecidesOnceByDominantAxis() {
        var lock = DragAxisLock()
        XCTAssertEqual(lock.feed(totalDx: 0.01, totalDy: 0.035), .undecided)   // < 0.045 moved
        XCTAssertEqual(lock.feed(totalDx: 0.01, totalDy: 0.05), .scroll)
        XCTAssertEqual(lock.feed(totalDx: 0.5, totalDy: 0.05), .scroll)        // latched
        lock.reset()
        XCTAssertEqual(lock.feed(totalDx: -0.05, totalDy: 0.01), .horizontal)
        lock.reset()
        // Diagonal within the 1.2 bias is not a scroll.
        XCTAssertEqual(lock.feed(totalDx: 0.035, totalDy: 0.04), .horizontal)
        lock.reset()
        XCTAssertEqual(lock.feed(totalDx: .nan, totalDy: 1), .undecided)
    }

    func testDragScrollIsDirectNaturalAndInvertible() {
        var s = DragScroller()
        // Slow drag (0.01 in 1/60 s = 0.6 /s): gain 1, no threshold — the first frame scrolls.
        XCTAssertEqual(s.feed(dy: 0.01, dt: 1.0 / 60), -3)   // finger up → content up (scroll down)
        XCTAssertEqual(s.feed(dy: -0.01, dt: 1.0 / 60), 3)
        s.invert = true
        XCTAssertEqual(s.feed(dy: 0.01), 3)
        XCTAssertEqual(s.feed(dy: .nan), 0)
        s.invert = false
        s.speed = 2
        XCTAssertEqual(s.feed(dy: 0.01), -6)
        s.speed = .nan
        XCTAssertEqual(s.speed, 1)
    }

    func testSubPixelMotionAccumulatesAndFastFlickGetsGain() {
        var s = DragScroller()
        var total = 0
        for _ in 0..<10 { total += s.feed(dy: 0.0006, dt: 1.0 / 60) }   // 0.2 px per frame
        XCTAssertEqual(total, -2)
        XCTAssertTrue(s.isBelowDeadzone(0.001))
        XCTAssertFalse(s.isBelowDeadzone(0.002))
        var fast = DragScroller()
        XCTAssertEqual(fast.feed(dy: 0.1, dt: 1.0 / 60), Int(-0.1 * 340 * 1.35))   // 6 /s → max gain
    }

    func testGainUsesSpeedNotFrameSize() {
        // The same finger speed at 30 Hz and 60 Hz scrolls the same distance per second.
        var a = DragScroller(), b = DragScroller()
        var ta = 0, tb = 0
        for _ in 0..<30 { ta += a.feed(dy: 0.05, dt: 1.0 / 30) }   // 1.5 /s
        for _ in 0..<60 { tb += b.feed(dy: 0.025, dt: 1.0 / 60) }
        XCTAssertEqual(Double(ta), Double(tb), accuracy: 2)
        // No dt (the backlog when the axis is decided) = gain 1.
        var c = DragScroller()
        XCTAssertEqual(c.feed(dy: 0.05), -17)
    }
}

final class SettingsMigrationTests: XCTestCase {
    private func v1Settings(_ edit: (inout AppSettings) -> Void = { _ in }) -> Data {
        var s = AppSettings()
        s.version = 1
        // The v1 defaults.
        for c in DefaultBindings.v2Changes {
            var m = s.mode(c.mode)
            m.bindings[c.trigger] = c.old
            s.modes[c.mode] = m
        }
        edit(&s)
        return s.encoded()
    }

    func testV1DefaultsMigrateToV2Defaults() {
        let migrated = AppSettings.decode(v1Settings())
        XCTAssertEqual(migrated.version, AppSettings.currentVersion)
        XCTAssertEqual(migrated.modes, DefaultBindings.modes)
    }

    func testCustomisedBindingsAreKept() {
        let custom = Action.typeText("mine")
        let data = v1Settings { s in
            s.modes[.general]?.bindings[.gesture(.swipeUp)] = custom
            s.modes[.claude]?.bindings[.button(.tv, .single)] = custom
            s.modes[.claude]?.bindings[.button(.mute, .single)] = custom
            s.modes[.chatgpt]?.bindings[.gesture(.swipeUp)] = Action.none
        }
        let m = AppSettings.decode(data)
        XCTAssertEqual(m.mode(.general).bindings[.gesture(.swipeUp)], custom)
        XCTAssertEqual(m.mode(.claude).bindings[.button(.tv, .single)], custom)
        // v3: Mute is handled by macOS, so even a customised binding on it is dropped.
        XCTAssertNil(m.mode(.claude).bindings[.button(.mute, .single)])
        XCTAssertEqual(m.mode(.chatgpt).bindings[.gesture(.swipeUp)], Action.none)
        // Untouched defaults still migrate.
        XCTAssertEqual(m.mode(.general).bindings[.gesture(.ringSpin)], Action.none)
        XCTAssertNil(m.mode(.chatgpt).bindings[.button(.playPause, .long)])
    }

    func testClaudeTVKeepsShiftTabIfMuteWasCustomised() {
        let custom = Action.media(.mute)
        let m = AppSettings.decode(v1Settings { s in
            s.modes[.claude]?.bindings[.button(.mute, .single)] = custom
        })
        XCTAssertNil(m.mode(.claude).bindings[.button(.mute, .single)])   // v3 drops it
        XCTAssertEqual(m.mode(.claude).bindings[.button(.tv, .single)],
                       .keystroke(KeyCombo(KeyCodes.tab, shift: true)))
    }

    func testV2FileIsNotMigratedAgain() {
        var s = AppSettings()
        s.modes[.general]?.bindings[.gesture(.swipeUp)] = .system(.missionControl)   // user re-added it
        let decoded = AppSettings.decode(s.encoded())
        XCTAssertEqual(decoded.mode(.general).bindings[.gesture(.swipeUp)], .system(.missionControl))
    }

    func testNewDefaults() {
        let r = BindingResolver(settings: AppSettings(), mode: .claude, mouseOverlay: false)
        XCTAssertEqual(r.action(for: .button(.tv, .single)), .app(.appWheel))
        XCTAssertEqual(r.action(for: .button(.tv, .double)), .system(.missionControl))
        XCTAssertNil(r.action(for: .gesture(.ringSpin)))
        XCTAssertNil(r.action(for: .gesture(.swipeUp)))
        XCTAssertEqual(r.action(for: .button(.back, .long)), .typeText("/clear"))
    }

    func testMediaKeysAreLeftToMacOS() {
        var s = AppSettings()
        s.modes[.general]?.bindings[.button(.volumeUp, .single)] = .mouse(.scrollUp)
        s.modes[.claude]?.bindings[.button(.playPause, .long)] = .typeText("/compact")
        let decoded = AppSettings.decode(s.encoded())
        for id in ModeID.allCases {
            for t in decoded.mode(id).bindings.keys {
                if case .button(let c, _) = t { XCTAssertFalse(c.isSystemHandled, "\(id) \(t)") }
            }
        }
        // Even if a binding sneaks in, the resolver never acts on them, and they never wait for
        // a double / long press.
        for mode in ModeID.allCases {
            let r = BindingResolver(settings: s, mode: mode, mouseOverlay: mode == .mouse)
            for c in RemoteControl.allCases where c.isSystemHandled {
                for k in PressKind.allCases { XCTAssertNil(r.action(for: .button(c, k))) }
                XCTAssertEqual(r.gestureConfig(for: c), GestureConfig())
            }
        }
        XCTAssertEqual(Set(RemoteControl.allCases.filter(\.isSystemHandled)),
                       [.mute, .playPause, .volumeUp, .volumeDown])
        XCTAssertTrue(RemoteControl.allCases.allSatisfy { $0.isSystemHandled == ($0.systemFunction != nil) })
    }

    func testClaudeDesktopLeavesClaudeModeOnlyIfListIsDefault() {
        var v2 = AppSettings()
        v2.version = 3
        v2.modes[.claude]?.bundleIDs = DefaultBindings.claudeBundleIDsV2
        let migrated = AppSettings.decode(v2.encoded())
        XCTAssertEqual(migrated.mode(.claude).bundleIDs, DefaultBindings.claudeBundleIDs)
        XCTAssertEqual(migrated.autoMode(forBundleID: "com.anthropic.claudefordesktop"), .general)
        XCTAssertEqual(migrated.autoMode(forBundleID: "com.apple.Terminal"), .claude)

        var custom = v2
        custom.modes[.claude]?.bundleIDs.append("com.example.term")
        XCTAssertTrue(AppSettings.decode(custom.encoded()).mode(.claude).bundleIDs
                        .contains("com.anthropic.claudefordesktop"))
    }

    func testNaturalScrollReadsOldInvertKey() {
        func decode(_ json: String) -> AppSettings { AppSettings.decode(Data(json.utf8)) }
        XCTAssertTrue(decode(#"{"version":2}"#).naturalScroll)
        XCTAssertTrue(decode(#"{"version":2,"invertRingScroll":false}"#).naturalScroll)
        XCTAssertFalse(decode(#"{"version":2,"invertRingScroll":true}"#).naturalScroll)
        XCTAssertFalse(decode(#"{"version":3,"naturalScroll":false,"invertRingScroll":false}"#).naturalScroll)
        XCTAssertEqual(decode(#"{"dragScrollSpeed":99,"pointerSpeed":-4}"#).dragScrollSpeed, 3)
        XCTAssertEqual(decode(#"{"dragScrollSpeed":99,"pointerSpeed":-4}"#).pointerSpeed, 0.3)
    }
}

final class BatteryTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(BatteryParsing.level([83]), 83)
        XCTAssertNil(BatteryParsing.level([]))
        XCTAssertNil(BatteryParsing.level([200]))
        // 0xEF from the A2854: present, discharging, not charging, good level.
        XCTAssertEqual(BatteryParsing.isCharging(powerState: [0xEF]), false)
        XCTAssertEqual(BatteryParsing.isCharging(powerState: [0xBB | 0x30]), true)
        XCTAssertNil(BatteryParsing.isCharging(powerState: [0x0F]))
        XCTAssertNil(BatteryParsing.isCharging(powerState: []))
    }

    func testLowBatteryWarnsOnceAndRearmsAfterCharging() {
        var w = LowBatteryWarning()
        XCTAssertFalse(w.shouldWarn(nil))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 40)))
        // Charging state not read yet: wait, and don't use the warning up.
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 10, charging: nil)))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 10, charging: true)))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 30)))
        XCTAssertTrue(w.shouldWarn(RemoteBattery(percent: 15)))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 14)))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 16)))      // jitter: no repeat
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 12, charging: true)))
        XCTAssertFalse(w.shouldWarn(RemoteBattery(percent: 80)))
        XCTAssertTrue(w.shouldWarn(RemoteBattery(percent: 9)))
        XCTAssertTrue(RemoteBattery(percent: 15).isLow)
        XCTAssertFalse(RemoteBattery(percent: 16).isLow)
        XCTAssertEqual(RemoteBattery(percent: 85).display, "85%")
    }
}

//
//  TouchInput.swift — the remote's touch surface via the private MultitouchSupport framework.
//
//  Adapted from upstream Siri-Remote-for-Vibe-Coding app/TouchHandler.swift and
//  app/CursorController.swift @ 4022d8d (GPL-3.0-or-later, see NOTICE).
//
//  The remote is the non-built-in multitouch device whose sensor surface is < 6000 units on its
//  long side (trackpads are > 12000). Frames arrive on a private MultitouchSupport thread:
//  - all touch maths runs there under `lock`;
//  - in mouse mode the pointer move / two-finger scroll is posted straight from that thread
//    (CGEvent posting is thread-safe; a main-thread hop per frame is what made upstream's cursor
//    stutter);
//  - everything that needs AppState / bindings (swipes, ring spin, ring angle) hops to main.
//
//  One contact means one thing. A one-finger contact is locked to an axis after ~0.03 of travel:
//  vertical → it scrolls the page directly like a Mac trackpad (posted from the MT thread, no
//  start threshold, no easing); otherwise it may end as a left / right swipe. If the ring spin
//  is bound, a contact that lands on the outer ring (radius ≥ 0.35) is a spin candidate instead.
//  A contact that spun or scrolled is never also a swipe.
//
import AppKit
import QuartzCore

/// What the touch surface reports to InputController (always delivered on main).
enum TouchEvent {
    /// One frame of an active ring spin, signed radians (counter-clockwise positive).
    case ringRotation(Double)
    /// The spin's finger lifted (or the gesture was cancelled).
    case ringSpinEnded
    /// Single finger on the ring: its angle (0 = right, CCW positive). Drives the app wheel.
    case ringAngle(Double)
    case swipe(TouchGesture)
    /// A new contact landed (lets InputController refresh `TouchConfig.wheelOpen`).
    case contactBegan
}

/// Settings the MT thread needs; written on main, read under the lock.
struct TouchConfig: Equatable {
    var mouseMode = false
    var pointerSpeed = 1.0
    /// gesture.ringSpin has an action in the current mode (unbound by default since v2).
    var ringSpinEnabled = false
    /// settings.naturalScroll: finger up → content up (drag scroll and two-finger scroll).
    var naturalScroll = true
    /// settings.dragScrollSpeed multiplier.
    var scrollSpeed = 1.0
    /// SystemScrollDirection.isNatural (macOS flips posted scroll events when it is on).
    var systemNaturalScroll = true
    /// The app wheel is open: one finger points at apps, no drag scroll.
    var wheelOpen = false
}

private func touchFrameCallback(device: MTDevice?, touches: UnsafeMutablePointer<MTTouch>?,
                                count: Int, timestamp: Double, frame: Int,
                                refcon: UnsafeMutableRawPointer?) {
    guard let refcon, let device else { return }
    Unmanaged<TouchInput>.fromOpaque(refcon).takeUnretainedValue()
        .handleFrame(device: device, touches: touches, count: count, timestamp: timestamp)
}

final class TouchInput {
    var onEvent: ((TouchEvent) -> Void)?

    private static let ringMinRadius = 0.35
    /// Tuning (hardware, morning): besides sweeping ≥ CircularScrollConfig.startThreshold
    /// (0.35 rad), a contact must travel this far (normalized) along the ring, staying at radius
    /// ≥ ringMinRadius, before it counts as a spin. Cuts false spins from straight edge swipes.
    private static let spinMinArcTravel = 0.25
    /// Ring angle for the wheel is reported a bit further in than the spin ring.
    private static let wheelMinRadius = 0.25
    private static let twoFingerScrollScale = 150.0
    /// Touches are ignored for this long after a clickpad button is released (the press is made
    /// through the glass, so the finger is still on it).
    private static let clickpadGrace: CFTimeInterval = 0.15

    private let lock = NSLock()
    // --- guarded by `lock` ---
    private var config = TouchConfig()
    private var clickpadDown = false
    private var clickpadGuardUntil: CFTimeInterval = 0
    private var activeDevice: UInt64?
    private var lastPosition: CGPoint?
    private var lastCount = 0
    private var startPosition: CGPoint = .zero
    private var startTime: Double = 0
    private var sessionMaxFingers = 0
    private var ringEligible = false
    private var spinActive = false
    private var arcTravel = 0.0
    private var didScroll = false
    private let detector = CircularScrollDetector(config: .default)
    private var pointer = PointerAcceleration()
    private var pixels = SubPixelAccumulator()
    private var displayBounds: [CGRect] = []
    private let swipes = SwipeClassifier()
    private var axisLock = DragAxisLock()
    private var scroller = DragScroller()
    /// Last vertical position that produced scroll (kept across sub-deadzone frames).
    private var scrollAnchorY = 0.0
    private var scrollAnchorTime = 0.0
    // --- main thread only ---
    private var devices: [UInt64: MTDevice] = [:]
    private var rescanTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    deinit { stop() }

    // MARK: Lifecycle (main thread)

    func start() {
        refreshDisplayBounds()
        rescan()
        // The surface stops delivering after sleep until it is restarted.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.stopAllDevices()
            self?.rescan()
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshDisplayBounds() }
    }

    /// The remote's buttons connected / disconnected (InputController). MultitouchSupport has no
    /// "device added" callback, so the surface list is re-read every 3 s — but only while the
    /// remote is connected. With the remote asleep nothing polls.
    func setRemotePresent(_ present: Bool) {
        if present {
            rescan()
            guard rescanTimer == nil else { return }
            // The surface can show up a moment after the buttons do.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.rescanTimer != nil else { return }
                self.rescan()
            }
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.rescan() }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            rescanTimer = timer
        } else {
            rescanTimer?.invalidate()
            rescanTimer = nil
            rescan()            // drops the surface that just went away
        }
    }

    func stop() {
        rescanTimer?.invalidate()
        rescanTimer = nil
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        wakeObserver = nil
        screenObserver = nil
        stopAllDevices()
    }

    func update(config: TouchConfig) {
        lock.lock()
        let modeChanged = config.mouseMode != self.config.mouseMode
        self.config = config
        pointer.speed = config.pointerSpeed
        scroller.invert = !config.naturalScroll
        scroller.speed = config.scrollSpeed
        if modeChanged { resetSession() }
        lock.unlock()
    }

    /// Select / ring buttons are pressed through the glass: mute the surface while one is down.
    func setClickpadDown(_ down: Bool) {
        lock.lock()
        clickpadDown = down
        if down {
            resetSession()
        } else {
            clickpadGuardUntil = CACurrentMediaTime() + Self.clickpadGrace
        }
        lock.unlock()
    }

    // MARK: Devices (main thread)

    private func deviceID(_ dev: MTDevice) -> UInt64 {
        var id: UInt64 = 0
        _ = MTDeviceGetDeviceID(dev, &id)
        return id
    }

    private func isRemoteSurface(_ dev: MTDevice) -> Bool {
        guard !MTDeviceIsBuiltIn(dev) else { return false }
        var w: Int32 = 0, h: Int32 = 0
        _ = MTDeviceGetSensorSurfaceDimensions(dev, &w, &h)
        let maxDim = max(w, h)
        return maxDim > 0 && maxDim < 6000
    }

    private func rescan() {
        guard let list = MTDeviceCreateList()?.takeRetainedValue() as? [MTDevice] else { return }
        var live: [UInt64: MTDevice] = [:]
        for dev in list where isRemoteSurface(dev) { live[deviceID(dev)] = dev }
        for id in Set(devices.keys).subtracting(live.keys) { stopDevice(id) }
        for (id, dev) in live {
            if let current = devices[id], MTDeviceIsRunning(current) { continue }
            if devices[id] != nil { stopDevice(id) }
            startDevice(dev, id: id)
        }
    }

    private func startDevice(_ dev: MTDevice, id: UInt64) {
        MTRegisterContactFrameCallbackWithRefcon(dev, touchFrameCallback, Unmanaged.passUnretained(self).toOpaque())
        let status = MTDeviceStart(dev, 0)
        devices[id] = dev
        Log.info("remote touch surface started id=\(id) status=\(status)")
    }

    private func stopDevice(_ id: UInt64) {
        guard let dev = devices.removeValue(forKey: id) else { return }
        MTUnregisterContactFrameCallback(dev, touchFrameCallback)
        _ = MTDeviceStop(dev)
        var out: [TouchEvent] = []
        lock.lock()
        if activeDevice == id {
            activeDevice = nil
            cancelSession(out: &out)
        }
        lock.unlock()
        // Main thread already: deliver synchronously so a stuck spin can't outlive its device.
        for e in out { onEvent?(e) }
        Log.info("remote touch surface stopped id=\(id)")
    }

    private func stopAllDevices() {
        for id in Array(devices.keys) { stopDevice(id) }
    }

    private func refreshDisplayBounds() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return }
        let rects = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        lock.lock()
        displayBounds = rects
        lock.unlock()
    }

    // MARK: Frames (MultitouchSupport thread)

    fileprivate func handleFrame(device: MTDevice, touches: UnsafeMutablePointer<MTTouch>?,
                                 count: Int, timestamp: Double) {
        var id: UInt64 = 0
        _ = MTDeviceGetDeviceID(device, &id)
        var out: [TouchEvent] = []
        lock.lock()
        process(id: id, touches: touches, count: count, timestamp: timestamp, out: &out)
        lock.unlock()
        guard !out.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let sink = self.onEvent else { return }
            for e in out { sink(e) }
        }
    }

    /// Caller holds `lock`.
    private func process(id: UInt64, touches: UnsafeMutablePointer<MTTouch>?, count: Int,
                         timestamp: Double, out: inout [TouchEvent]) {
        // Several surfaces (a second remote): the one that touched last owns the gesture; a stale
        // empty frame from the other cannot end it.
        if count > 0 {
            if let active = activeDevice, active != id { cancelSession(out: &out) }
            activeDevice = id
        } else if activeDevice != id {
            return
        }

        if clickpadDown || CACurrentMediaTime() < clickpadGuardUntil {
            cancelSession(out: &out)
            return
        }

        var sumX = 0.0, sumY = 0.0, fingers = 0
        if let touches, count > 0 {
            for i in 0..<min(count, 16) {
                let t = touches[i]
                guard t.state == MTTouchStateTouching || t.state == MTTouchStateMakeTouch else { continue }
                let x = Double(t.normalizedVector.position.x), y = Double(t.normalizedVector.position.y)
                guard x.isFinite, y.isFinite else { continue }
                sumX += x
                sumY += y
                fingers += 1
            }
        }
        guard fingers > 0 else {
            endTouch(timestamp: timestamp, out: &out)
            return
        }
        let pos = CGPoint(x: sumX / Double(fingers), y: sumY / Double(fingers))
        sessionMaxFingers = max(sessionMaxFingers, fingers)

        guard let last = lastPosition else {
            // Touch start: where the finger landed decides what this contact is for.
            startPosition = pos
            startTime = timestamp
            lastPosition = pos
            lastCount = fingers
            sessionMaxFingers = fingers
            ringEligible = config.ringSpinEnabled
                && PadGeometry.radius(x: pos.x, y: pos.y) >= Self.ringMinRadius
            spinActive = false
            arcTravel = 0
            didScroll = false
            detector.reset()
            pixels.reset()
            axisLock.reset()
            scroller.reset()
            scrollAnchorY = Double(pos.y)
            scrollAnchorTime = timestamp
            out.append(.contactBegan)
            if fingers == 1 { reportAngle(pos, out: &out) }
            return
        }

        let dx = Double(pos.x - last.x), dy = Double(pos.y - last.y)
        defer { lastCount = fingers }

        if fingers == 1 && lastCount == 1 {
            reportAngle(pos, out: &out)
            if ringEligible {
                if PadGeometry.radius(x: last.x, y: last.y) >= Self.ringMinRadius,
                   PadGeometry.radius(x: pos.x, y: pos.y) >= Self.ringMinRadius {
                    arcTravel += (dx * dx + dy * dy).squareRoot()
                }
                let radians = detector.feed(x: pos.x, y: pos.y)
                if radians != 0, arcTravel >= Self.spinMinArcTravel { spinActive = true; didScroll = true }
                if spinActive {
                    out.append(.ringRotation(radians))
                    lastPosition = pos
                    return
                }
            }
            // While the app wheel is open the finger points at apps, so it moves neither the
            // pointer (mouse mode) nor the page.
            guard config.mouseMode, !config.wheelOpen else {
                // One-finger feature: a contact that ever had a second finger never drag-scrolls.
                if !ringEligible && !config.wheelOpen && sessionMaxFingers == 1 {
                    dragScroll(pos, timestamp: timestamp)
                }
                lastPosition = pos
                return
            }
            // Jitter deadzone: keep the anchor so slow deliberate motion still accumulates.
            if pointer.isBelowDeadzone(dx: dx, dy: dy) { return }
            movePointer(pointer.screenDelta(dx: dx, dy: dy))
            lastPosition = pos
        } else if fingers == 2 && lastCount == 2 {
            if config.mouseMode {
                // Natural: content follows the fingers (finger up → wheel1 negative = scroll down).
                let k = Self.twoFingerScrollScale * config.scrollSpeed * (config.naturalScroll ? -1 : 1)
                scroll(x: Int32(max(min(-dx * k, 500), -500)),
                       y: Int32(max(min(dy * k, 500), -500)))
                if (dx * dx + dy * dy).squareRoot() > 0.004 { didScroll = true }
            }
            lastPosition = pos
        } else {
            lastPosition = pos
        }
    }

    /// One-finger drag in normal mode: lock the axis, then scroll 1:1 on a vertical contact.
    /// Caller holds `lock`.
    private func dragScroll(_ pos: CGPoint, timestamp: Double) {
        let wasUndecided = axisLock.intent == .undecided
        let intent = axisLock.feed(totalDx: Double(pos.x - startPosition.x),
                                   totalDy: Double(pos.y - startPosition.y))
        guard intent == .scroll else { return }
        // The anchor starts at the landing point, so the travel before the axis was decided
        // scrolls too (no start threshold) — at gain 1, so a slow start doesn't jump.
        let dy = Double(pos.y) - scrollAnchorY
        guard wasUndecided || !scroller.isBelowDeadzone(dy) else { return }
        let dt = wasUndecided ? 0 : timestamp - scrollAnchorTime
        scrollAnchorY = Double(pos.y)
        scrollAnchorTime = timestamp
        didScroll = true
        let px = scroller.feed(dy: dy, dt: dt)
        scroll(x: 0, y: Int32(max(min(px, 2000), -2000)))
    }

    private func reportAngle(_ pos: CGPoint, out: inout [TouchEvent]) {
        guard PadGeometry.radius(x: pos.x, y: pos.y) >= Self.wheelMinRadius else { return }
        out.append(.ringAngle(PadGeometry.angle(x: pos.x, y: pos.y)))
    }

    /// Finger(s) lifted normally: maybe a swipe. Caller holds `lock`.
    private func endTouch(timestamp: Double, out: inout [TouchEvent]) {
        guard let last = lastPosition else { return }
        defer { resetSession() }
        if spinActive { out.append(.ringSpinEnded) }
        // A touch that scrolled is only a scroll; mouse mode has no swipes; swipes are one finger.
        guard !didScroll, !config.mouseMode, sessionMaxFingers == 1 else { return }
        // Vertical motion is scrolling, so only left / right swipes exist (a horizontally locked
        // stroke that curves vertically must not fire a stored swipeUp / swipeDown binding).
        if let g = swipes.classify(dx: Double(last.x - startPosition.x),
                                   dy: Double(last.y - startPosition.y),
                                   duration: timestamp - startTime),
           g == .swipeLeft || g == .swipeRight {
            out.append(.swipe(g))
        }
    }

    /// Drop the current contact without producing a swipe. Caller holds `lock`.
    private func cancelSession(out: inout [TouchEvent]) {
        if spinActive { out.append(.ringSpinEnded) }
        resetSession()
    }

    /// Caller holds `lock`.
    private func resetSession() {
        lastPosition = nil
        lastCount = 0
        sessionMaxFingers = 0
        ringEligible = false
        spinActive = false
        arcTravel = 0
        didScroll = false
        axisLock.reset()
        scroller.reset()
        detector.reset()
        pixels.reset()
    }

    // MARK: Output from the MT thread (mouse mode only)

    private func movePointer(_ delta: (dx: Double, dy: Double)) {
        let step = pixels.add(dx: delta.dx, dy: delta.dy)
        guard step.dx != 0 || step.dy != 0 else { return }
        let current = CGEvent(source: nil)?.location ?? .zero
        let target = DisplayClamp.clamp(CGPoint(x: current.x + CGFloat(step.dx), y: current.y + CGFloat(step.dy)),
                                        from: current, displays: displayBounds)
        let buttonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let type: CGEventType = buttonDown ? .leftMouseDragged : .mouseMoved
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: target, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    /// Traditional wheel values (y > 0 = scroll up). Caller holds `lock` (reads config).
    private func scroll(x: Int32, y: Int32) {
        guard x != 0 || y != 0 else { return }
        let y = SystemScrollDirection.toPosted(y, systemNatural: config.systemNaturalScroll)
        let x = SystemScrollDirection.toPosted(x, systemNatural: config.systemNaturalScroll)
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}

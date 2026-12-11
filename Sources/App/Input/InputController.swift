//
//  InputController.swift — remote buttons + touch surface → gestures → actions (main thread).
//
//  RemoteHID (buttons) → GestureEngine (single / double / long / repeat / hold) → BindingResolver
//  → ActionRunner. TouchInput (touch surface) → vertical drag scrolls directly; left / right
//  swipes (and the ring spin, if bound) → bindings.
//  While the app wheel is open, ring / Select / Back / TV and the touch ring drive the wheel
//  instead of the bindings.
//
import AppKit
import Combine

final class InputController: InputSystem {
    private let state: AppState
    private let hid = RemoteHID()
    private let touch = TouchInput()
    private let battery = RemoteBatteryMonitor()
    private var lowBattery = LowBatteryWarning()
    private let runner: ActionRunner
    private lazy var engine = GestureEngine { [weak self] control in
        self?.state.resolver.gestureConfig(for: control) ?? GestureConfig()
    }
    private var ticker: Timer?
    private var started = false
    private var seizeApplied: Bool?
    /// False when IOKit refused to open the remote (Input Monitoring missing): then the touch
    /// surface keeps being looked for, as its presence can't be told from the buttons.
    private var hidOpened = false
    private var cancellables: Set<AnyCancellable> = []

    /// Buttons whose down edge went to the wheel; their up edge is swallowed too.
    private var wheelCaptured: Set<RemoteControl> = []
    private var clickpadHeld: Set<RemoteControl> = []

    // Ring spin state for the current contact.
    private var spinAction: Action?
    private var spinScroll = RingScrollIntegrator()
    private var spinStepper: SpinStepper?

    private static let clickpad: Set<RemoteControl> = [.select, .ringUp, .ringDown, .ringLeft, .ringRight]

    init(state: AppState) {
        self.state = state
        runner = ActionRunner(state: state)
    }

    func start() {
        guard !started else { return }
        started = true
        hid.onButton = { [weak self] control, down in self?.button(control, down: down) }
        hid.onConnectionChange = { [weak self] connected in self?.connectionChanged(connected) }
        touch.onEvent = { [weak self] event in self?.touchEvent(event) }
        battery.onUpdate = { [weak self] reading in self?.batteryChanged(reading) }
        SystemScrollDirection.onChange = { [weak self] in self?.pushTouchConfig() }
        // Every executed action, macro steps included, may change what touch should do.
        runner.didRun = { [weak self] in self?.pushTouchConfig() }
        applySeize()
        pushTouchConfig()
        touch.start()

        state.$mouseMode
            .removeDuplicates()
            .sink { [weak self] on in
                // @Published delivers before the property is set: pass the new value.
                self?.pushTouchConfig(mouseMode: on)
            }
            .store(in: &cancellables)

        state.$voiceState
            .removeDuplicates()
            .filter { $0 == .idle }
            // Let the result capsule ("✓ 已粘贴", 2 s) finish first.
            .debounce(for: .seconds(2.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.checkLowBattery() }
            .store(in: &cancellables)

        state.$activeMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] mode in
                self?.pushTouchConfig(mode: mode)   // the menu bar shows the mode; no popup
            }
            .store(in: &cancellables)
    }

    func stop() {
        guard started else { return }
        started = false
        cancellables.removeAll()
        forward(engine.reset())
        stopTicker()
        touch.stop()
        hid.stop()
        battery.stop()
        seizeApplied = nil
        wheelCaptured.removeAll()
        clickpadHeld.removeAll()
        endSpin()
        pushedTouchConfig = nil
        updateWheelSync(wheelOpen: false)
        state.remoteConnected = false
    }

    func settingsDidChange() {
        guard started else { return }
        applySeize()
        // A mode's app list may have changed: re-pick the mode for the current frontmost app now
        // rather than at the next app switch.
        state.updateActiveMode()
        pushTouchConfig()
    }

    private var pushedTouchConfig: TouchConfig?

    /// Sends what the touch thread needs, if it changed. `mode` / `mouseMode` override the state
    /// values from inside @Published sinks (which fire before the new value is stored).
    private func pushTouchConfig(mode: ModeID? = nil, mouseMode: Bool? = nil) {
        guard started else { return }
        let mouse = mouseMode ?? state.mouseMode
        let resolver = BindingResolver(settings: state.settings, mode: mode ?? state.activeMode, mouseOverlay: mouse)
        let config = TouchConfig(mouseMode: mouse,
                                 pointerSpeed: state.settings.pointerSpeed,
                                 ringSpinEnabled: resolver.action(for: .gesture(.ringSpin)) != nil,
                                 naturalScroll: state.settings.naturalScroll,
                                 scrollSpeed: state.settings.dragScrollSpeed,
                                 systemNaturalScroll: SystemScrollDirection.isNatural,
                                 wheelOpen: state.wheel?.isOpen == true)
        updateWheelSync(wheelOpen: config.wheelOpen)
        guard config != pushedTouchConfig else { return }
        pushedTouchConfig = config
        touch.update(config: config)
    }

    /// The wheel can also close without us (its own timeout, a mouse click, voice starting), so
    /// while it is open re-check every 0.1 s; a stale `wheelOpen` would block drag scrolling.
    private var wheelSyncTimer: Timer?

    private func updateWheelSync(wheelOpen: Bool) {
        if wheelOpen {
            guard wheelSyncTimer == nil else { return }
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.pushTouchConfig() }
            timer.tolerance = 0.03
            RunLoop.main.add(timer, forMode: .common)
            wheelSyncTimer = timer
        } else {
            wheelSyncTimer?.invalidate()
            wheelSyncTimer = nil
        }
    }

    private func applySeize() {
        let seize = state.settings.seizeRemote
        guard seize != seizeApplied else { return }
        // Re-opening drops any held button; end a hold cleanly first.
        forward(engine.reset())
        stopTicker()
        wheelCaptured.removeAll()
        clickpadHeld.removeAll()
        touch.setClickpadDown(false)
        seizeApplied = seize
        hidOpened = hid.start(seize: seize)
        state.remoteConnected = hid.isConnected
        touch.setRemotePresent(hid.isConnected || !hidOpened)
        battery.remoteConnected(hid.isConnected, ids: hid.physicalDeviceIDs)
    }

    private func batteryChanged(_ reading: RemoteBattery?) {
        if state.remoteBattery != reading { state.remoteBattery = reading }
        checkLowBattery()
    }

    /// The HUD drops toasts while recording / transcribing, so the one-time warning waits until
    /// voice is idle (re-checked from the voiceState sink) instead of being used up unseen.
    private func checkLowBattery() {
        guard state.voiceState == .idle else { return }
        if lowBattery.shouldWarn(state.remoteBattery), let reading = state.remoteBattery {
            state.hud?.showToast("遥控器电量低：\(reading.percent)%，请充电", systemImage: "battery.25")
        }
    }

    private func connectionChanged(_ connected: Bool) {
        state.remoteConnected = connected
        battery.remoteConnected(connected, ids: hid.physicalDeviceIDs)
        touch.setRemotePresent(connected || !hidOpened)
        if !connected {
            endSpin()
            forward(engine.reset())
            stopTicker()
            wheelCaptured.removeAll()
            clickpadHeld.removeAll()
            touch.setClickpadDown(false)
        }
    }

    // MARK: Buttons

    private func button(_ control: RemoteControl, down: Bool) {
        // macOS handles these itself (RemoteControl.isSystemHandled); nothing for the app to do.
        if control.isSystemHandled { return }
        if Self.clickpad.contains(control) {
            if down { clickpadHeld.insert(control) } else { clickpadHeld.remove(control) }
            touch.setClickpadDown(!clickpadHeld.isEmpty)
        }
        if down, let wheel = state.wheel, wheel.isOpen, let input = WheelInput.forControl(control) {
            wheelCaptured.insert(control)
            switch input {
            case .move(let delta): wheel.moveSelection(by: delta)
            case .confirm: wheel.confirm()
            case .close: wheel.close()
            }
            pushTouchConfig()
            return
        }
        if !down, wheelCaptured.remove(control) != nil { return }

        let now = ProcessInfo.processInfo.systemUptime
        forward(down ? engine.down(control, at: now) : engine.up(control, at: now))
        pushTouchConfig()   // an action may have opened the wheel or changed mouse mode
        updateTicker()
    }

    private func forward(_ events: [GestureEvent]) {
        for event in events {
            switch event {
            case .press(let control, let kind):
                if let action = state.resolver.action(for: .button(control, kind)) { runner.run(action) }
            case .repeatPress(let control):
                if let action = state.resolver.action(for: .button(control, .single)) { runner.run(action) }
            case .holdBegan:
                state.voice?.beginHold()
            case .holdEnded:
                state.voice?.endHold()
            }
        }
        // Actions can open / close the wheel or toggle mouse mode (tick-fired presses included).
        if !events.isEmpty { pushTouchConfig() }
    }

    // MARK: 60 Hz ticks, only while the engine needs them

    private func updateTicker() {
        if engine.needsTicks {
            guard ticker == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else {
            stopTicker()
        }
    }

    private func tick() {
        forward(engine.tick(at: ProcessInfo.processInfo.systemUptime))
        updateTicker()
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: Touch

    private func touchEvent(_ event: TouchEvent) {
        let wheelOpen = state.wheel?.isOpen == true
        switch event {
        case .ringAngle(let angle):
            if wheelOpen { state.wheel?.pointSelection(angle: angle) }
        case .ringRotation(let radians):
            // While the wheel is open the finger points at apps directly (ringAngle); a relative
            // spin on top of that would fight it.
            guard !wheelOpen else { return }
            spin(radians)
        case .ringSpinEnded:
            endSpin()
        case .contactBegan:
            pushTouchConfig()
        case .swipe(let gesture):
            guard !wheelOpen, !state.mouseMode,
                  let action = state.resolver.action(for: .gesture(gesture)) else { return }
            runner.run(action)
            pushTouchConfig()
        }
    }

    private func spin(_ radians: Double) {
        if spinAction == nil {
            // Resolved once per contact, so a mode change mid-spin doesn't switch behaviour.
            spinAction = state.resolver.action(for: .gesture(.ringSpin)) ?? Action.none
            spinScroll.reset()
            if case .spinSteps(_, _, let degrees) = spinAction { spinStepper = SpinStepper(stepDegrees: degrees) }
        }
        switch spinAction {
        case .scroll(let speed):
            var pixels = spinScroll.feed(radians, speed: speed * state.settings.dragScrollSpeed)
            if !state.settings.naturalScroll { pixels = -pixels }
            runner.scroll(pixels: pixels)
        case .spinSteps(let cw, let ccw, _):
            guard var stepper = spinStepper else { return }
            let steps = stepper.feed(radians)
            spinStepper = stepper
            for _ in 0..<min(abs(steps), 8) { runner.run(steps > 0 ? cw : ccw) }
        default:
            break
        }
    }

    private func endSpin() {
        spinAction = nil
        spinStepper = nil
        spinScroll.reset()
    }
}

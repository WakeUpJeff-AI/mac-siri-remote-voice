//
//  ActionRunner.swift — executes an `Action` (main thread).
//
//  Security (docs/SECURITY.md): actions are a closed enum. The only processes ever launched are
//  /usr/sbin/screencapture and /usr/bin/pmset with fixed arguments (no shell); the only
//  AppleScript is the fixed System Events desktop-switch key code. Typed text goes through
//  CGEvent unicode strings, never the clipboard.
//
//  Media keys, desktop switching and window control are adapted from upstream
//  Siri-Remote-for-Vibe-Coding (app/MediaController.swift, app/Spaces.swift,
//  app/WindowControl.swift @ 4022d8d, GPL-3.0-or-later).
//
import AppKit
import ApplicationServices

final class ActionRunner {
    private let state: AppState
    private var lastClick: (at: TimeInterval, count: Int64) = (0, 0)
    private var lastPermissionToast: TimeInterval = -100

    /// Called after each executed action (InputController re-syncs touch state).
    var didRun: (() -> Void)?

    init(state: AppState) { self.state = state }

    func run(_ action: Action) { run(action, depth: 0) }

    private func run(_ action: Action, depth: Int) {
        defer { didRun?() }
        switch action {
        case .none:
            break
        case .keystroke(let k):
            guard checkAccessibility() else { return }
            KeySender.post(k)
        case .typeText(let text):
            guard checkAccessibility() else { return }
            KeySender.type(text)
        case .openApp(let bundleID, let name):
            openApp(bundleID: bundleID, name: name)
        case .media(let m):
            guard checkAccessibility() else { return }
            MediaKeys.post(m)
        case .system(let s):
            runSystem(s)
        case .window(let w):
            guard checkAccessibility() else { return }
            WindowControl.perform(w)
        case .mouse(let m):
            runMouse(m)
        case .app(let a):
            runApp(a)
        case .scroll(let speed):
            // On a button (not the ring): one notch down per press.
            guard checkAccessibility() else { return }
            ScrollSender.post(pixels: Int32(max(min(-120 * speed, 2000), -2000)))
        case .spinSteps:
            break   // only meaningful on the ring; handled by InputController
        case .macro(let list):
            guard depth < MacroLimits.maxDepth else {
                Log.error("macro nested deeper than \(MacroLimits.maxDepth); ignored")
                return
            }
            runSequence(Array(list.prefix(MacroLimits.maxSteps)), index: 0, depth: depth + 1)
        }
    }

    private func runSequence(_ list: [Action], index: Int, depth: Int) {
        guard index < list.count else { return }
        run(list[index], depth: depth)
        guard index + 1 < list.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + MacroLimits.stepDelay) { [weak self] in
            self?.runSequence(list, index: index + 1, depth: depth)
        }
    }

    /// Posting events silently does nothing without Accessibility; say so (at most every 10 s).
    fileprivate func checkAccessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPermissionToast > 10 {
            lastPermissionToast = now
            state.hud?.showToast("需要「辅助功能」权限：设置 → 状态", systemImage: "lock.shield")
        }
        Log.error("action skipped: Accessibility not granted")
        return false
    }

    // MARK: Apps

    private func openApp(bundleID: String, name: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            state.hud?.showToast("找不到 App：\(name)", systemImage: "questionmark.app")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // Opens it, or brings it to the front if it is already running.
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { Log.error("open \(bundleID) failed: \(error.localizedDescription)") }
        }
    }

    private func runApp(_ a: AppAction) {
        switch a {
        case .voiceHold:
            break   // hold-to-talk is driven by GestureEngine holdBegan / holdEnded
        case .pasteLastTranscript:
            state.voice?.pasteLastTranscript()
        case .appWheel:
            state.wheel?.open(apps: state.settings.wheelApps)
        case .cycleMode:
            state.cycleManualMode()
        case .openSettings:
            state.openSettings()
        }
    }

    // MARK: Mouse

    private func runMouse(_ m: MouseAction) {
        switch m {
        case .toggleMouseMode: state.setMouseMode(!state.mouseMode)
        case .exitMouseMode: state.setMouseMode(false)
        case .leftClick: guard checkAccessibility() else { return }; click(right: false)
        case .rightClick: guard checkAccessibility() else { return }; click(right: true)
        case .scrollUp: guard checkAccessibility() else { return }; ScrollSender.post(pixels: 120)
        case .scrollDown: guard checkAccessibility() else { return }; ScrollSender.post(pixels: -120)
        }
    }

    private func click(right: Bool) {
        let pos = CGEvent(source: nil)?.location ?? .zero
        // Consecutive left clicks within the system interval count as double / triple clicks.
        let now = ProcessInfo.processInfo.systemUptime
        var count: Int64 = 1
        if !right, now - lastClick.at <= NSEvent.doubleClickInterval { count = min(lastClick.count + 1, 3) }
        if !right { lastClick = (now, count) }
        let (downType, upType, button): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        for type in [downType, upType] {
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pos,
                                  mouseButton: button) else { continue }
            e.setIntegerValueField(.mouseEventClickState, value: count)
            e.post(tap: .cghidEventTap)
        }
    }

    // MARK: System

    private func runSystem(_ s: SystemAction) {
        switch s {
        case .missionControl:
            _ = Dock.send("com.apple.expose.awake", missionControlFallback: true)
        case .appExpose:
            if !Dock.send("com.apple.expose.front.awake", missionControlFallback: false) { unavailable() }
        case .showDesktop:
            if !Dock.send("com.apple.showdesktop.awake", missionControlFallback: false) { unavailable() }
        case .previousDesktop:
            Spaces.switchSpace(-1)
        case .nextDesktop:
            Spaces.switchSpace(1)
        case .screenshotArea:
            screenshot(interactive: true)
        case .screenshotFull:
            screenshot(interactive: false)
        case .lockScreen:
            if !LoginFramework.lockScreen() {
                state.hud?.showToast("锁屏失败", systemImage: "lock.slash")
            }
        case .displaySleep:
            launch("/usr/bin/pmset", ["displaysleepnow"])
        }
    }

    private func unavailable() {
        state.hud?.showToast("此操作在当前系统不可用", systemImage: "exclamationmark.triangle")
    }

    private func screenshot(interactive: Bool) {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let file = desktop.appendingPathComponent("截屏 \(f.string(from: Date())).png").path
        launch("/usr/sbin/screencapture", interactive ? ["-i", file] : [file])
    }

    /// Fixed system tools only (see header). No shell, arguments passed as an array.
    private func launch(_ path: String, _ arguments: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        do { try p.run() } catch { Log.error("launch \(path) failed: \(error.localizedDescription)") }
    }
}

// MARK: - Keyboard

private enum KeySender {
    static func post(_ k: KeyCombo) {
        var flags: CGEventFlags = []
        if k.command { flags.insert(.maskCommand) }
        if k.shift { flags.insert(.maskShift) }
        if k.option { flags.insert(.maskAlternate) }
        if k.control { flags.insert(.maskControl) }
        if (123...126).contains(k.keyCode) { flags.insert([.maskNumericPad, .maskSecondaryFn]) }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(k.keyCode), keyDown: down)
            else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }

    /// Types text as unicode key events in short chunks (never via the clipboard).
    static func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for chunk in TextChunker.chunks(text) {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                chunk.withUnsafeBufferPointer { buf in
                    e.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                }
                e.post(tap: .cghidEventTap)
            }
        }
    }
}

private enum ScrollSender {
    /// Positive = scroll up (show what is above; content moves down), whatever the system's
    /// scroll direction (SystemScrollDirection compensates).
    static func post(pixels: Int32) {
        let wheel = SystemScrollDirection.toPosted(pixels)
        guard wheel != 0 else { return }
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: wheel, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}

/// macOS applies the user's "natural scrolling" preference (System Settings › Trackpad / Mouse)
/// to posted scroll events too — measured on hardware 2026-10-21: with it on, a wheel1 of −N
/// moved the content down. The app's own direction setting must not depend on that preference,
/// so every scroll the app posts goes through `toPosted`.
enum SystemScrollDirection {
    private static let key = "com.apple.swipescrolldirection"
    private static var cached: Bool?
    private static var observer: NSObjectProtocol?

    /// The system preference (default on). Main thread.
    static var isNatural: Bool {
        if let cached { return cached }
        let value = UserDefaults.standard.object(forKey: key) as? Bool ?? true
        cached = value
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("SwipeScrollDirectionDidChangeNotification"),
                object: nil, queue: .main
            ) { _ in
                cached = nil
                onChange?()
            }
        }
        return value
    }

    /// Called (main thread) when the system preference changes.
    static var onChange: (() -> Void)?

    /// Traditional wheel value (positive = scroll up) → what to post so it lands that way.
    static func toPosted(_ wheel: Int32, systemNatural: Bool = isNatural) -> Int32 {
        systemNatural ? -wheel : wheel
    }
}

// MARK: - Media keys (NX_SYSDEFINED, subtype 8)

private enum MediaKeys {
    // IOKit ev_keymap.h NX_KEYTYPE_* values.
    private static func code(_ m: MediaKey) -> Int {
        switch m {
        case .volumeUp: return 0      // NX_KEYTYPE_SOUND_UP
        case .volumeDown: return 1    // NX_KEYTYPE_SOUND_DOWN
        case .mute: return 7          // NX_KEYTYPE_MUTE
        case .playPause: return 16    // NX_KEYTYPE_PLAY
        case .next: return 17         // NX_KEYTYPE_NEXT
        case .previous: return 18     // NX_KEYTYPE_PREVIOUS
        }
    }

    static func post(_ m: MediaKey) {
        let key = code(m)
        func event(down: Bool) -> CGEvent? {
            NSEvent.otherEvent(with: .systemDefined, location: .zero,
                               modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00),
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                               context: nil, subtype: 8,
                               data1: (key << 16) | ((down ? 0xa : 0xb) << 8), data2: -1)?.cgEvent
        }
        event(down: true)?.post(tap: .cgSessionEventTap)
        // Key-up scheduled, not slept for: the main thread also services HID callbacks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            event(down: false)?.post(tap: .cgSessionEventTap)
        }
    }
}

// MARK: - Dock (Mission Control, App Exposé, Show Desktop)

private enum Dock {
    private typealias SendFn = @convention(c) (CFString, Int32) -> Void
    private static let send: SendFn? = {
        // CoreDockSendNotification lives in HIServices (ApplicationServices), already linked.
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: SendFn.self)
    }()

    /// Returns false when the private call is unavailable. Only Mission Control has a public
    /// fallback (opening Mission Control.app); the caller tells the user for the others.
    static func send(_ notification: String, missionControlFallback: Bool) -> Bool {
        if let send {
            send(notification as CFString, 0)
            return true
        }
        guard missionControlFallback else {
            Log.error("CoreDockSendNotification unavailable; \(notification) skipped")
            return false
        }
        Log.error("CoreDockSendNotification unavailable; opening Mission Control.app instead")
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}

// MARK: - Desktops (the one allowed AppleScript)

private enum Spaces {
    /// Synthesized ⌃← / ⌃→ is ignored by WindowServer and private CGS calls don't move the screen
    /// (measured upstream), so this goes through System Events with a FIXED script. Needs the
    /// Automation → System Events permission (macOS asks once).
    ///
    /// Runs on a private serial queue: the first run (permission prompt, System Events launch) can
    /// block for a second or more, and the main thread must keep receiving HID edges meanwhile.
    /// NSAppleScript is not thread-safe, so both scripts are compiled and only ever used there.
    private static let queue = DispatchQueue(label: "io.github.wakeupjeff-ai.siri-remote-voice.spaces", qos: .userInitiated)
    private static var scripts: (left: NSAppleScript, right: NSAppleScript)?   // queue only

    static func switchSpace(_ direction: Int) {
        queue.async {
            if scripts == nil,
               let left = NSAppleScript(source: "tell application \"System Events\" to key code 123 using control down"),
               let right = NSAppleScript(source: "tell application \"System Events\" to key code 124 using control down") {
                left.compileAndReturnError(nil)
                right.compileAndReturnError(nil)
                scripts = (left, right)
            }
            guard let scripts else { return }
            var error: NSDictionary?
            (direction < 0 ? scripts.left : scripts.right).executeAndReturnError(&error)
            guard let error else { return }
            let code = (error[NSAppleScript.errorNumber] as? Int).map(String.init) ?? "?"
            DispatchQueue.main.async {
                Log.error("desktop switch refused by System Events: \(code)")
                AppState.shared.hud?.showToast("切换桌面需要「自动化 → System Events」权限", systemImage: "lock.shield")
            }
        }
    }
}

// MARK: - Lock screen

private enum LoginFramework {
    private typealias LockFn = @convention(c) () -> Int32
    private static let lock: LockFn? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
                                  RTLD_NOW),
              let sym = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(sym, to: LockFn.self)
    }()

    static func lockScreen() -> Bool {
        guard let lock else {
            Log.error("SACLockScreenImmediate unavailable")
            return false
        }
        _ = lock()
        return true
    }
}

// MARK: - Windows (Accessibility, focused window of the frontmost app)

private enum WindowControl {
    private static let fullScreenAttribute = "AXFullScreen" as CFString

    static func perform(_ action: WindowAction) {
        guard let (name, window) = focusedWindow() else { return }
        switch action {
        case .minimize:
            setBool(window, kAXMinimizedAttribute as CFString, true, what: "minimize", app: name)
        case .toggleFullScreen:
            var current: CFTypeRef?
            let isFull = AXUIElementCopyAttributeValue(window, fullScreenAttribute, &current) == .success
                && (current as? Bool ?? false)
            setBool(window, fullScreenAttribute, !isFull, what: "fullscreen", app: name)
        case .close:
            var button: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
                  let raw = button, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
                Log.info("close: \(name) window has no close button")
                return
            }
            // Pressing the red button closes the WINDOW (⌘W would close a tab in tabbed apps).
            AXUIElementPerformAction(raw as! AXUIElement, kAXPressAction as CFString)  // CF type checked above
        case .leftHalf, .rightHalf, .maximize, .center:
            tile(window, action, app: name)
        }
    }

    private static func tile(_ window: AXUIElement, _ action: WindowAction, app: String) {
        guard let current = frame(of: window) else {
            Log.info("tile: \(app) window has no frame")
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let visibles = NSScreen.screens.map {
            WindowGeometry.axRect(fromCocoa: $0.visibleFrame, primaryHeight: primaryHeight)
        }
        guard let visible = WindowGeometry.screen(for: current, among: visibles),
              let target = WindowGeometry.frame(for: action, window: current, visible: visible) else { return }
        // Position, size, position again: some apps clamp the size against the old position.
        setPosition(window, target.origin)
        setSize(window, target.size)
        setPosition(window, target.origin)
    }

    private static func focusedWindow() -> (String, AXUIElement)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? app.bundleIdentifier ?? "?"
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?
        let got = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focused)
        guard got == .success, let raw = focused, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            Log.info("window: no focused window for \(name) (AX \(got.rawValue))")
            return nil
        }
        return (name, raw as! AXUIElement)  // CF type checked above
    }

    private static func setBool(_ window: AXUIElement, _ attr: CFString, _ value: Bool, what: String, app: String) {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, attr, &settable) == .success, settable.boolValue else {
            Log.info("\(what): \(app) window does not support it")
            return
        }
        let result = AXUIElementSetAttributeValue(window, attr, value as CFBoolean)
        if result != .success { Log.info("\(what): \(app) failed (AX \(result.rawValue))") }
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),   // CF type checked above
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func setPosition(_ window: AXUIElement, _ point: CGPoint) {
        var p = point
        if let v = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v)
        }
    }

    private static func setSize(_ window: AXUIElement, _ size: CGSize) {
        var s = size
        if let v = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v)
        }
    }
}

extension ActionRunner {
    /// Ring-spin scrolling (InputController). Positive = scroll up.
    func scroll(pixels: Int) {
        guard pixels != 0, checkAccessibility() else { return }
        ScrollSender.post(pixels: Int32(max(min(pixels, 2000), -2000)))
    }
}

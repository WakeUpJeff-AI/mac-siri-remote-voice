//
//  DefaultBindings.swift
//
//  The default layout. `general` is the base layer;
//  other modes only list what they change.
//
//  Settings v3: Mute, Play/Pause and Volume ± are handled by macOS itself
//  (RemoteControl.isSystemHandled), so no mode binds them.
//
//  Settings v2: a one-finger vertical drag on the touch surface scrolls, so swipe up / down can't
//  fire and the ring spin is unbound; what they did moved to buttons. `v2Changes` migrates a v1
//  settings file wherever it still holds the old default.
//
import Foundation

enum DefaultBindings {
    private static func key(_ code: UInt16, cmd: Bool = false, shift: Bool = false,
                            ctrl: Bool = false) -> Action {
        .keystroke(KeyCombo(code, command: cmd, shift: shift, control: ctrl))
    }
    private static func b(_ c: RemoteControl, _ k: PressKind = .single) -> Trigger { .button(c, k) }

    static let general: [Trigger: Action] = [
        b(.siri): .app(.voiceHold),
        b(.siri, .double): .app(.pasteLastTranscript),
        b(.select): key(KeyCodes.returnKey),
        b(.select, .long): .mouse(.toggleMouseMode),
        b(.ringUp): key(KeyCodes.up),
        b(.ringDown): key(KeyCodes.down),
        b(.ringLeft): key(KeyCodes.left),
        b(.ringRight): key(KeyCodes.right),
        b(.back): key(KeyCodes.escape),
        b(.back, .long): key(KeyCodes.z, cmd: true),
        b(.tv): .app(.appWheel),
        b(.tv, .double): .system(.missionControl),
        b(.tv, .long): .app(.cycleMode),
        b(.power): .system(.displaySleep),
        .gesture(.swipeLeft): .system(.previousDesktop),
        .gesture(.swipeRight): .system(.nextDesktop),
        // Vertical drag = scroll (TouchInput), so swipe up / down never fire.
        .gesture(.ringSpin): .none,
    ]

    static let claude: [Trigger: Action] = [
        b(.back): key(KeyCodes.escape),
        b(.back, .double): key(KeyCodes.c, ctrl: true),
        b(.back, .long): .typeText("/clear"),
        .gesture(.swipeLeft): .typeText("/model"),
    ]

    static let chrome: [Trigger: Action] = [
        b(.ringLeft): key(KeyCodes.leftBracket, cmd: true),
        b(.ringRight): key(KeyCodes.rightBracket, cmd: true),
        .gesture(.swipeLeft): key(KeyCodes.tab, shift: true, ctrl: true),
        .gesture(.swipeRight): key(KeyCodes.tab, ctrl: true),
    ]

    /// Nothing differs from 通用 since v3 (its Play/Pause bindings went with the media keys);
    /// the mode stays so the user can customise ChatGPT separately.
    static let chatgpt: [Trigger: Action] = [:]

    static let mouse: [Trigger: Action] = [
        b(.select): .mouse(.leftClick),
        b(.select, .double): .mouse(.rightClick),
        b(.select, .long): .mouse(.toggleMouseMode),
        b(.back): .mouse(.exitMouseMode),
        // Swipes are pointer movement in mouse mode, not gestures.
        .gesture(.swipeLeft): .none,
        .gesture(.swipeRight): .none,
        .gesture(.swipeUp): .none,
        .gesture(.swipeDown): .none,
    ]

    /// One default change from settings v1 → v2: in `mode`, `trigger` goes from `old` to `new`
    /// (nil = not bound in that mode).
    struct Change {
        let mode: ModeID
        let trigger: Trigger
        let old: Action?
        let new: Action?
        /// Apply only if this other trigger (same mode, also in v2Changes) still held its v1
        /// default before migrating — keeps moved actions from being lost.
        var dependsOn: Trigger? = nil
    }

    static let v2Changes: [Change] = [
        Change(mode: .general, trigger: .gesture(.swipeUp), old: .system(.missionControl), new: nil),
        Change(mode: .general, trigger: .gesture(.swipeDown), old: .system(.showDesktop), new: nil),
        Change(mode: .general, trigger: .gesture(.ringSpin), old: .scroll(speed: 1), new: Action.none),
        Change(mode: .general, trigger: b(.tv, .double), old: nil, new: .system(.missionControl)),
        // ⇧Tab moves from TV to Mute; if the user customised Mute, keep it on TV.
        Change(mode: .claude, trigger: b(.tv), old: key(KeyCodes.tab, shift: true), new: nil,
               dependsOn: b(.mute)),
        Change(mode: .claude, trigger: b(.mute), old: nil, new: key(KeyCodes.tab, shift: true)),
        Change(mode: .claude, trigger: .gesture(.swipeUp), old: .typeText("/compact"), new: nil),
        Change(mode: .claude, trigger: b(.playPause, .long), old: nil, new: .typeText("/compact")),
        Change(mode: .claude, trigger: .gesture(.swipeDown), old: .typeText("/clear"), new: nil),
        Change(mode: .claude, trigger: b(.back, .long), old: nil, new: .typeText("/clear")),
        Change(mode: .chatgpt, trigger: .gesture(.swipeUp), old: key(KeyCodes.n, cmd: true), new: nil),
        Change(mode: .chatgpt, trigger: b(.playPause, .long), old: nil, new: key(KeyCodes.n, cmd: true)),
    ]

    /// Claude Code mode is for terminals. The Claude desktop app used to be listed too (≤ v2
    /// defaults), but terminal keys (Esc, ⇧Tab, /clear) misbehave there, so since v3 it uses 通用.
    static let claudeBundleIDs = ["com.apple.Terminal", "com.googlecode.iterm2",
                                  "com.mitchellh.ghostty", "dev.warp.Warp-Stable"]
    static let claudeBundleIDsV2 = ["com.anthropic.claudefordesktop"] + claudeBundleIDs

    /// Browsers that share the "Chrome" mode: the same back / forward / tab shortcuts work in all.
    static let browserBundleIDs = ["com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac",
                                   "company.thebrowser.Browser", "com.brave.Browser"]

    static let modes: [ModeID: Mode] = [
        .general: Mode(id: .general, bindings: general),
        .claude: Mode(id: .claude, bundleIDs: claudeBundleIDs, bindings: claude),
        .chrome: Mode(id: .chrome, bundleIDs: browserBundleIDs, bindings: chrome),
        .chatgpt: Mode(id: .chatgpt, bundleIDs: ["com.openai.chat"], bindings: chatgpt),
        .mouse: Mode(id: .mouse, bindings: mouse),
    ]

    /// The app wheel's built-in default: apps every Mac has.
    static let wheelApps: [AppRef] = [
        AppRef(bundleID: "com.apple.Safari", name: "Safari"),
        AppRef(bundleID: "com.apple.Terminal", name: "终端"),
        AppRef(bundleID: "com.apple.finder", name: "访达"),
        AppRef(bundleID: "com.apple.systempreferences", name: "系统设置"),
    ]

    /// Suggested wheel apps; on first launch (and "恢复默认列表") the app keeps the ones that are
    /// installed on this Mac.
    static let wheelCandidates: [AppRef] = [
        AppRef(bundleID: "com.anthropic.claudefordesktop", name: "Claude"),
        AppRef(bundleID: "com.openai.chat", name: "ChatGPT"),
        AppRef(bundleID: "com.google.Chrome", name: "Chrome"),
    ] + wheelApps
}

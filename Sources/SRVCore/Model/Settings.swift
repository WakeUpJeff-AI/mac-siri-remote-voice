//
//  Settings.swift
//
//  Everything the user can configure, persisted as JSON (the API key is NOT here — APIKeyStore).
//  Decoding is forgiving: unknown or broken entries fall back to defaults instead of failing.
//
import Foundation

enum ModeID: String, Codable, CaseIterable, Hashable {
    case general, claude, chrome, chatgpt, mouse

    var displayName: String {
        switch self {
        case .general: return "通用"
        case .claude: return "Claude Code"
        case .chrome: return "浏览器"
        case .chatgpt: return "ChatGPT"
        case .mouse: return "鼠标模式"
        }
    }

    /// Modes chosen by the frontmost app. `general` is the fallback, `mouse` is an overlay.
    static let appModes: [ModeID] = [.claude, .chrome, .chatgpt]
}

struct AppRef: Hashable, Codable {
    var bundleID: String
    var name: String
}

struct Mode: Hashable, Codable {
    var id: ModeID
    /// Frontmost-app bundle IDs that activate this mode (empty for general / mouse).
    var bundleIDs: [String]
    /// Overrides on top of `general` (general itself holds the base layer).
    var bindings: [Trigger: Action]

    init(id: ModeID, bundleIDs: [String] = [], bindings: [Trigger: Action] = [:]) {
        self.id = id
        self.bundleIDs = bundleIDs
        self.bindings = bindings
    }

    private enum K: String, CodingKey { case id, bundleIDs, bindings }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = try c.decode(ModeID.self, forKey: .id)
        bundleIDs = (try? c.decode([String].self, forKey: .bundleIDs)) ?? []
        // Stored as { "button.back.single": <Action>, … }; skip entries that no longer decode.
        var result: [Trigger: Action] = [:]
        if let raw = try? c.decode([String: LenientAction].self, forKey: .bindings) {
            for (key, value) in raw {
                if let trigger = Trigger(key: key), let action = value.action { result[trigger] = action }
            }
        }
        bindings = result
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encode(bundleIDs, forKey: .bundleIDs)
        var raw: [String: Action] = [:]
        for (t, a) in bindings { raw[t.key] = a }
        try c.encode(raw, forKey: .bindings)
    }
}

private struct LenientAction: Decodable {
    let action: Action?
    init(from decoder: Decoder) throws { action = try? Action(from: decoder) }
}

struct VoiceSettings: Hashable, Codable {
    var model = "gpt-transcribe"
    var languages = ["zh", "en"]
    var prompt = ""
    var autoPaste = true
    var pressEnterAfterPaste = false
    var endpoint = "https://api.openai.com/v1/audio/transcriptions"
    /// Seconds into a recording at which to warn (the remote stops streaming at 60 s).
    var warnAtSeconds = 50

    init() {}

    init(from decoder: Decoder) throws {
        let d = VoiceSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = (try? c.decode(String.self, forKey: .model)) ?? d.model
        languages = (try? c.decode([String].self, forKey: .languages)) ?? d.languages
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? d.prompt
        autoPaste = (try? c.decode(Bool.self, forKey: .autoPaste)) ?? d.autoPaste
        pressEnterAfterPaste = (try? c.decode(Bool.self, forKey: .pressEnterAfterPaste)) ?? d.pressEnterAfterPaste
        endpoint = (try? c.decode(String.self, forKey: .endpoint)) ?? d.endpoint
        warnAtSeconds = (try? c.decode(Int.self, forKey: .warnAtSeconds)) ?? d.warnAtSeconds
    }

    /// Hosts the API key may be sent to. Pinned so that an edited settings file can't redirect the
    /// key elsewhere (security review L5).
    static let allowedHosts: Set<String> = ["api.openai.com"]

    /// Only https endpoints on an allowed host are accepted (docs/SECURITY.md).
    var validatedEndpoint: URL? {
        guard let url = URL(string: endpoint), url.scheme == "https",
              let host = url.host?.lowercased(), Self.allowedHosts.contains(host),
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}

struct AppSettings: Hashable, Codable {
    static let currentVersion = 4

    var version = AppSettings.currentVersion
    var voice = VoiceSettings()
    var soundsEnabled = true
    var historyEnabled = true
    var launchAtLogin = true
    /// Show the current mode as small text next to the menu bar icon.
    var showModeInMenuBar = true
    /// Open the remote exclusively so macOS doesn't also react to its buttons.
    var seizeRemote = true
    /// Disconnect from the capture helper (which then stops capturing Bluetooth) once the remote
    /// has been away for a minute, and reconnect when it comes back. Off = capture whenever the
    /// app runs.
    var pauseCaptureWhenRemoteAway = false
    var modes: [ModeID: Mode] = DefaultBindings.modes
    var wheelApps: [AppRef] = DefaultBindings.wheelApps
    /// Pointer speed in mouse mode (1 = normal).
    var pointerSpeed = 1.0
    /// Scroll direction for every touch scroll (one-finger drag, two-finger scroll in mouse mode,
    /// ring spin): true = natural, like a Mac trackpad (finger up → content up). Settings files
    /// from v1.0 / v1.1 stored the inverse as `invertRingScroll`; that key is still read.
    var naturalScroll = true
    /// Touch scroll speed multiplier (1 = normal): one-finger drag, mouse-mode two-finger scroll
    /// and ring-spin scroll.
    var dragScrollSpeed = 1.0

    static let pointerSpeedRange = 0.3...3.0
    static let dragScrollSpeedRange = 0.1...3.0

    init() {}

    private enum K: String, CodingKey {
        case version, voice, soundsEnabled, historyEnabled, launchAtLogin, showModeInMenuBar, seizeRemote, modes
        case pauseCaptureWhenRemoteAway
        case wheelApps, pointerSpeed, invertRingScroll, naturalScroll, dragScrollSpeed
    }

    init(from decoder: Decoder) throws {
        let d = AppSettings()
        let c = try decoder.container(keyedBy: K.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? d.version
        voice = (try? c.decode(VoiceSettings.self, forKey: .voice)) ?? d.voice
        soundsEnabled = (try? c.decode(Bool.self, forKey: .soundsEnabled)) ?? d.soundsEnabled
        historyEnabled = (try? c.decode(Bool.self, forKey: .historyEnabled)) ?? d.historyEnabled
        launchAtLogin = (try? c.decode(Bool.self, forKey: .launchAtLogin)) ?? d.launchAtLogin
        showModeInMenuBar = (try? c.decode(Bool.self, forKey: .showModeInMenuBar)) ?? d.showModeInMenuBar
        seizeRemote = (try? c.decode(Bool.self, forKey: .seizeRemote)) ?? d.seizeRemote
        pauseCaptureWhenRemoteAway = (try? c.decode(Bool.self, forKey: .pauseCaptureWhenRemoteAway))
            ?? d.pauseCaptureWhenRemoteAway
        wheelApps = (try? c.decode([AppRef].self, forKey: .wheelApps)) ?? d.wheelApps
        pointerSpeed = Self.clamp((try? c.decode(Double.self, forKey: .pointerSpeed)) ?? d.pointerSpeed,
                                  Self.pointerSpeedRange, default: d.pointerSpeed)
        if let natural = try? c.decode(Bool.self, forKey: .naturalScroll) {
            naturalScroll = natural
        } else if let invert = try? c.decode(Bool.self, forKey: .invertRingScroll) {
            naturalScroll = !invert
        }
        dragScrollSpeed = Self.clamp((try? c.decode(Double.self, forKey: .dragScrollSpeed)) ?? d.dragScrollSpeed,
                                     Self.dragScrollSpeedRange, default: d.dragScrollSpeed)
        var modes = d.modes
        if let list = try? c.decode([Mode].self, forKey: .modes) {
            for m in list { modes[m.id] = m }
        }
        self.modes = modes
        if version < 2 { migrateToV2() }
        if version < 4 { migrateClaudeDesktopOut() }
        removeSystemKeyBindings()
        version = max(version, Self.currentVersion)
    }

    /// v1 → v2 default changes (DefaultBindings.v2Changes), applied only where the stored binding
    /// still equals the old default, so anything the user customised is left alone.
    mutating func migrateToV2() {
        let before = modes
        let changes = DefaultBindings.v2Changes
        for change in changes {
            var mode = self.mode(change.mode)
            guard mode.bindings[change.trigger] == change.old else { continue }
            if let dep = change.dependsOn,
               let depChange = changes.first(where: { $0.mode == change.mode && $0.trigger == dep }),
               (before[change.mode] ?? Mode(id: change.mode)).bindings[dep] != depChange.old { continue }
            mode.bindings[change.trigger] = change.new
            modes[change.mode] = mode
        }
    }

    /// v4 (app 2.0): the Claude desktop app leaves Claude Code mode, if the app list is still the
    /// default. (v3 was a pre-release 2.0 build that already stripped the media keys.)
    mutating func migrateClaudeDesktopOut() {
        var claude = mode(.claude)
        guard claude.bundleIDs == DefaultBindings.claudeBundleIDsV2 else { return }
        claude.bundleIDs = DefaultBindings.claudeBundleIDs
        modes[.claude] = claude
    }

    /// v3: macOS handles Mute / Play-Pause / Volume ± itself, so bindings on them could never
    /// work (they'd run twice). Dropped from every mode, whatever the file's version.
    mutating func removeSystemKeyBindings() {
        for (id, var mode) in modes {
            let before = mode.bindings.count
            mode.bindings = mode.bindings.filter { trigger, _ in
                if case .button(let c, _) = trigger { return !c.isSystemHandled }
                return true
            }
            if mode.bindings.count != before { modes[id] = mode }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(version, forKey: .version)
        try c.encode(voice, forKey: .voice)
        try c.encode(soundsEnabled, forKey: .soundsEnabled)
        try c.encode(historyEnabled, forKey: .historyEnabled)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(showModeInMenuBar, forKey: .showModeInMenuBar)
        try c.encode(seizeRemote, forKey: .seizeRemote)
        try c.encode(pauseCaptureWhenRemoteAway, forKey: .pauseCaptureWhenRemoteAway)
        try c.encode(ModeID.allCases.compactMap { modes[$0] }, forKey: .modes)
        try c.encode(wheelApps, forKey: .wheelApps)
        try c.encode(pointerSpeed, forKey: .pointerSpeed)
        try c.encode(naturalScroll, forKey: .naturalScroll)
        try c.encode(dragScrollSpeed, forKey: .dragScrollSpeed)
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>, default d: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : d
    }

    // MARK: Convenience

    func mode(_ id: ModeID) -> Mode { modes[id] ?? Mode(id: id) }

    /// Mode chosen automatically for a frontmost app.
    func autoMode(forBundleID bundleID: String?) -> ModeID {
        guard let bundleID else { return .general }
        for id in ModeID.appModes where mode(id).bundleIDs.contains(bundleID) { return id }
        return .general
    }

    mutating func resetMode(_ id: ModeID) {
        modes[id] = DefaultBindings.modes[id] ?? Mode(id: id)
    }

    static func decode(_ data: Data) -> AppSettings {
        (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    func encoded() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
}

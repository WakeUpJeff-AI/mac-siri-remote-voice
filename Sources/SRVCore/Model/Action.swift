//
//  Action.swift
//
//  Everything a remote input can do. A closed set by design (docs/SECURITY.md): no shell commands,
//  no AppleScript, no arbitrary file access. ActionRunner (app) executes these.
//
import Foundation

/// A keyboard shortcut: macOS virtual key code + modifiers.
struct KeyCombo: Hashable, Codable {
    var keyCode: UInt16
    var command = false
    var shift = false
    var option = false
    var control = false

    init(_ keyCode: UInt16, command: Bool = false, shift: Bool = false,
         option: Bool = false, control: Bool = false) {
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// Human-readable form, e.g. "⌃⇧Tab".
    var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        return s + KeyCodes.name(keyCode)
    }
}

enum MediaKey: String, Codable, CaseIterable, Hashable {
    case playPause, next, previous, volumeUp, volumeDown, mute
}

enum SystemAction: String, Codable, CaseIterable, Hashable {
    case missionControl, appExpose, showDesktop, previousDesktop, nextDesktop
    case screenshotArea, screenshotFull, lockScreen, displaySleep
}

enum WindowAction: String, Codable, CaseIterable, Hashable {
    case leftHalf, rightHalf, maximize, center, minimize, close, toggleFullScreen
}

enum MouseAction: String, Codable, CaseIterable, Hashable {
    case toggleMouseMode, exitMouseMode, leftClick, rightClick, scrollUp, scrollDown
}

enum AppAction: String, Codable, CaseIterable, Hashable {
    case voiceHold          // hold to talk (only meaningful on a button's single press)
    case pasteLastTranscript
    case appWheel
    case cycleMode
    case openSettings
}

indirect enum Action: Hashable, Codable {
    /// Explicitly do nothing (also blocks inheritance from the base mode).
    case none
    case keystroke(KeyCombo)
    case typeText(String)
    case openApp(bundleID: String, name: String)
    case media(MediaKey)
    case system(SystemAction)
    case window(WindowAction)
    case mouse(MouseAction)
    case app(AppAction)
    /// Continuous scrolling, for the ring spin. `speed` is a multiplier (1 = normal).
    case scroll(speed: Double)
    /// Ring spin in steps: one action per `stepDegrees` clockwise / counter-clockwise.
    case spinSteps(clockwise: Action, counterClockwise: Action, stepDegrees: Double)
    /// Several actions in a row (small delay between them).
    case macro([Action])

    /// Held buttons with these actions auto-repeat (arrows, volume, scrolling).
    var isRepeatable: Bool {
        switch self {
        case .keystroke(let k):
            return !k.command && !k.control && !k.option && KeyCodes.repeatable.contains(k.keyCode)
        case .media(let m): return m == .volumeUp || m == .volumeDown
        case .mouse(let m): return m == .scrollUp || m == .scrollDown
        default: return false
        }
    }

    var isVoiceHold: Bool { self == .app(.voiceHold) }

    /// Only these are valid on `gesture.ringSpin`.
    var isSpinAction: Bool {
        switch self {
        case .scroll, .spinSteps, .none: return true
        default: return false
        }
    }
}

/// macOS virtual key codes used by presets and the shortcut recorder.
enum KeyCodes {
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51
    static let escape: UInt16 = 53, forwardDelete: UInt16 = 117
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let pageUp: UInt16 = 116, pageDown: UInt16 = 121, home: UInt16 = 115, end: UInt16 = 119
    static let a: UInt16 = 0, c: UInt16 = 8, l: UInt16 = 37, n: UInt16 = 45, r: UInt16 = 15
    static let t: UInt16 = 17, v: UInt16 = 9, w: UInt16 = 13, x: UInt16 = 7, z: UInt16 = 6
    static let f: UInt16 = 3, k: UInt16 = 40
    static let leftBracket: UInt16 = 33, rightBracket: UInt16 = 30, grave: UInt16 = 50

    static let repeatable: Set<UInt16> = [left, right, up, down, delete, forwardDelete,
                                          pageUp, pageDown, tab, space]

    static func name(_ code: UInt16) -> String {
        if let n = names[code] { return n }
        return "键\(code)"
    }

    static let names: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
        40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T",
        32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 117: "⌦",
        123: "←", 124: "→", 125: "↓", 126: "↑", 116: "PageUp", 121: "PageDown",
        115: "Home", 119: "End", 33: "[", 30: "]", 50: "`", 27: "-", 24: "=", 41: ";",
        39: "'", 43: ",", 47: ".", 44: "/", 42: "\\",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
}

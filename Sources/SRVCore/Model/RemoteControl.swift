//
//  RemoteControl.swift
//
//  The physical inputs of a 3rd-gen Siri Remote (A2854) and how they arrive over HID.
//  HID table follows upstream Siri-Remote-for-Vibe-Coding `identifyButton`.
//
import Foundation

enum RemoteControl: String, Codable, CaseIterable, Hashable {
    case siri, back, tv, playPause, volumeUp, volumeDown, mute, power
    case select, ringUp, ringDown, ringLeft, ringRight

    var displayName: String {
        switch self {
        case .siri: return "Siri 键"
        case .back: return "返回键"
        case .tv: return "TV 键"
        case .playPause: return "播放/暂停"
        case .volumeUp: return "音量 +"
        case .volumeDown: return "音量 −"
        case .mute: return "静音键"
        case .power: return "电源键"
        case .select: return "中间确认键"
        case .ringUp: return "外圈 上"
        case .ringDown: return "外圈 下"
        case .ringLeft: return "外圈 左"
        case .ringRight: return "外圈 右"
        }
    }

    /// Keys macOS always handles itself (hardware test 2026-10-21): the remote's own button
    /// service (AppleEmbeddedBluetoothButtons) delivers them to the system even while the HID
    /// device is seized. Binding anything else to them would run twice (e.g. volume moved two
    /// steps, Play/Pause toggled media *and* pressed Return), so the app never acts on them and
    /// the Settings window doesn't offer them.
    var isSystemHandled: Bool {
        switch self {
        case .mute, .playPause, .volumeUp, .volumeDown: return true
        default: return false
        }
    }

    /// What macOS does with a system-handled key (shown in Settings).
    var systemFunction: String? {
        switch self {
        case .mute: return "静音 / 取消静音"
        case .playPause: return "播放 / 暂停"
        case .volumeUp: return "音量调大"
        case .volumeDown: return "音量调小"
        default: return nil
        }
    }

    /// Maps an HID (usage page, usage) pair from the remote to a control.
    static func fromHID(usagePage: UInt32, usage: UInt32) -> RemoteControl? {
        switch (usagePage, usage) {
        case (0x0C, 0x42): return .ringUp
        case (0x0C, 0x43): return .ringDown
        case (0x0C, 0x44): return .ringLeft
        case (0x0C, 0x45): return .ringRight
        case (0x0C, 0x04): return .siri
        case (0x0C, 0x60), (0x0C, 0x223): return .tv
        case (0x0C, 0x80), (0x0C, 0x41), (0x09, 0x01): return .select
        case (0x0C, 0xCD): return .playPause
        case (0x0C, 0xE9): return .volumeUp
        case (0x0C, 0xEA): return .volumeDown
        case (0x0C, 0xE2), (0x0C, 0x20): return .mute
        case (0x0C, 0x30): return .power
        case (0x0C, 0x224), (0x0C, 0x40), (0x01, 0x86), (0x01, 0x40): return .back
        default: return nil
        }
    }
}

/// Touch-surface gestures (MultitouchSupport). The whole clickpad, ring included, is touch-sensitive.
enum TouchGesture: String, Codable, CaseIterable, Hashable {
    case swipeUp, swipeDown, swipeLeft, swipeRight
    case ringSpin          // circling a finger on the outer ring

    var displayName: String {
        switch self {
        case .swipeUp: return "触控 上滑"
        case .swipeDown: return "触控 下滑"
        case .swipeLeft: return "触控 左滑"
        case .swipeRight: return "触控 右滑"
        case .ringSpin: return "外圈 转圈"
        }
    }
}

enum PressKind: String, Codable, CaseIterable, Hashable {
    case single, double, long

    var displayName: String {
        switch self {
        case .single: return "单击"
        case .double: return "双击"
        case .long: return "长按"
        }
    }
}

/// What a binding is attached to. Encoded as a stable string key, e.g. "button.back.long",
/// "gesture.swipeUp", so settings files stay readable and diffable.
enum Trigger: Hashable, Codable, CustomStringConvertible {
    case button(RemoteControl, PressKind)
    case gesture(TouchGesture)

    var key: String {
        switch self {
        case .button(let c, let k): return "button.\(c.rawValue).\(k.rawValue)"
        case .gesture(let g): return "gesture.\(g.rawValue)"
        }
    }

    init?(key: String) {
        let parts = key.split(separator: ".").map(String.init)
        if parts.count == 3, parts[0] == "button",
           let c = RemoteControl(rawValue: parts[1]), let k = PressKind(rawValue: parts[2]) {
            self = .button(c, k)
        } else if parts.count == 2, parts[0] == "gesture", let g = TouchGesture(rawValue: parts[1]) {
            self = .gesture(g)
        } else {
            return nil
        }
    }

    var description: String { key }

    var displayName: String {
        switch self {
        case .button(let c, let k): return "\(c.displayName) · \(k.displayName)"
        case .gesture(let g): return g.displayName
        }
    }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let t = Trigger(key: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown trigger \(s)"))
        }
        self = t
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(key)
    }

    static var all: [Trigger] {
        RemoteControl.allCases.flatMap { c in PressKind.allCases.map { Trigger.button(c, $0) } }
            + TouchGesture.allCases.map { Trigger.gesture($0) }
    }
}

//
//  RemoteBattery.swift
//
//  The remote's battery as read over the BLE Battery Service, plus the low-battery rule.
//
import Foundation

struct RemoteBattery: Equatable {
    static let lowThreshold = 15
    var percent: Int
    /// nil until the power state has been read (the level often arrives first).
    var charging: Bool? = false

    var isLow: Bool { percent <= Self.lowThreshold && charging != true }

    /// "85%", "12%（充电中）"
    var display: String { "\(percent)%" + (charging == true ? "（充电中）" : "") }
}

enum BatteryParsing {
    /// Battery Level (0x2A19): one byte, 0–100.
    static func level(_ bytes: [UInt8]) -> Int? {
        guard let b = bytes.first, b <= 100 else { return nil }
        return Int(b)
    }

    /// Battery Power State (0x2A1A): bits 4–5 are the charging state (0b11 = charging,
    /// 0b10 = not charging, 0b01 = unknown / not chargeable, 0b00 = unknown).
    static func isCharging(powerState bytes: [UInt8]) -> Bool? {
        guard let b = bytes.first else { return nil }
        switch (b >> 4) & 0b11 {
        case 0b11: return true
        case 0b10: return false
        default: return nil
        }
    }
}

/// Warns once when the battery drops to the low threshold; re-arms after it is charged above
/// `rearmAbove` (so jitter around 15% doesn't repeat the toast).
struct LowBatteryWarning {
    var rearmAbove = 20
    private var warned = false

    init(rearmAbove: Int = 20) { self.rearmAbove = rearmAbove }

    /// True when the toast should be shown now. A reading whose charging state is still unknown
    /// never consumes the warning (a charging remote must not get the toast).
    mutating func shouldWarn(_ battery: RemoteBattery?) -> Bool {
        guard let battery, let charging = battery.charging else { return false }
        if battery.percent > rearmAbove || charging {
            warned = false
            return false
        }
        guard battery.isLow, !warned else { return false }
        warned = true
        return true
    }
}

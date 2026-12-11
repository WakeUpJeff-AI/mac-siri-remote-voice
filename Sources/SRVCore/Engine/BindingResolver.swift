//
//  BindingResolver.swift
//
//  Which action a trigger maps to right now: mouse overlay (if on) → active mode → general.
//  An explicit `.none` stops the lookup (that is how a mode disables a base binding).
//
import Foundation

struct BindingResolver {
    var settings: AppSettings
    var mode: ModeID
    var mouseOverlay: Bool

    func action(for trigger: Trigger) -> Action? {
        // macOS handles these keys itself; acting on them too would double them up.
        if case .button(let control, _) = trigger, control.isSystemHandled { return nil }
        var chain: [ModeID] = []
        if mouseOverlay { chain.append(.mouse) }
        if mode != .general && mode != .mouse { chain.append(mode) }
        chain.append(.general)
        for id in chain {
            if let action = settings.mode(id).bindings[trigger] {
                return action == .none ? nil : action
            }
        }
        return nil
    }

    func gestureConfig(for control: RemoteControl) -> GestureConfig {
        let single = action(for: .button(control, .single))
        return GestureConfig(hasDouble: action(for: .button(control, .double)) != nil,
                             hasLong: action(for: .button(control, .long)) != nil,
                             repeats: single?.isRepeatable ?? false,
                             isHold: single?.isVoiceHold ?? false)
    }
}

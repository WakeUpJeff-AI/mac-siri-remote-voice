//
//  Interfaces.swift — the seams between the app's modules.
//
//  Input/   implements InputSystem, uses HUDPresenting + AppWheelPresenting + VoiceControlling
//  Voice/   implements VoiceControlling, uses HUDPresenting
//  UI/      implements HUDPresenting, AppWheelPresenting, StatusMenu, Settings window
//  Core/    AppState, AppDelegate wiring, SettingsStore, Log
//
import AppKit

enum VoiceState: Equatable {
    case idle
    case recording(startedAt: Date)
    case transcribing
    case error(String)
}

/// The remote-mic voice pipeline (helper socket → decode → OpenAI → paste).
protocol VoiceControlling: AnyObject {
    /// Siri pressed (hold-to-talk binding).
    func beginHold()
    /// Siri released.
    func endHold()
    func pasteLastTranscript()
    /// Connect to / disconnect from the capture helper (pause voice from the menu).
    func setCaptureEnabled(_ enabled: Bool)
    /// Re-check whether the helper is installed (called by the 状态 tab while it is on screen),
    /// so nothing has to poll for it in the background.
    func refreshHelperPresence()
}

/// The small capsule at the top of the screen.
protocol HUDPresenting: AnyObject {
    /// Called ~10×/s while recording. `level` 0…1.
    func showRecording(elapsed: TimeInterval, level: Float, warning: String?)
    func showTranscribing()
    func showResult(_ text: String, pasted: Bool)
    func showError(_ message: String)
    /// Short message (mode change, mouse mode on/off…). Auto-hides.
    func showToast(_ message: String, systemImage: String)
    func hide()
}

/// The app-switcher wheel overlay. While open it receives remote input instead of the bindings.
protocol AppWheelPresenting: AnyObject {
    var isOpen: Bool { get }
    func open(apps: [AppRef])
    /// Ring presses / arrows: move highlight by ±1.
    func moveSelection(by delta: Int)
    /// Finger on the touch ring: highlight the app at this angle (radians, 0 = right, CCW positive).
    func pointSelection(angle: Double)
    /// Activates the highlighted app and closes. Returns it.
    @discardableResult func confirm() -> AppRef?
    func close()
}

/// Remote buttons + touch surface → gestures → actions.
protocol InputSystem: AnyObject {
    func start()
    func stop()
    /// Settings changed (bindings, seize, pointer speed…): re-read from AppState.
    func settingsDidChange()
}

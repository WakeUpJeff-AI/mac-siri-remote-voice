//
//  AppDelegate.swift — creates the modules and wires them through AppState.
//
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState.shared
    private var hud: HUDController!
    private var wheel: AppWheelController!
    private var voice: VoiceController!
    private var input: InputController!
    private var statusMenu: StatusMenuController!
    private var settingsWindow: SettingsWindowController!
    private var frontmostObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        hud = HUDController()
        wheel = AppWheelController()
        voice = VoiceController(state: state)
        input = InputController(state: state)
        settingsWindow = SettingsWindowController(state: state)
        statusMenu = StatusMenuController(state: state)

        state.hud = hud
        state.wheel = wheel
        state.voice = voice
        state.input = input
        state.openSettings = { [weak self] in self?.settingsWindow.show() }

        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Our own Settings window coming forward is not a context switch.
            guard app?.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            self?.state.frontmostBundleID = app?.bundleIdentifier
            self?.state.updateActiveMode()
        }
        state.frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        state.updateActiveMode()

        voice.setCaptureEnabled(state.captureEnabled)
        input.start()
        LaunchAtLogin.apply(state.settings.launchAtLogin)
        if !Onboarding.isComplete { settingsWindow.show() }
        Log.info("launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        input.stop()
        voice.setCaptureEnabled(false)
    }
}

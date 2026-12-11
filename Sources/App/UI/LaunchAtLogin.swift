//
//  LaunchAtLogin.swift — login item via SMAppService, and the first-launch flag.
//
import Foundation
import ServiceManagement

enum LaunchAtLogin {
    enum State { case enabled, requiresApproval, disabled }

    /// What macOS actually has (not what settings asked for).
    static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        default: return .disabled
        }
    }

    static var isEnabled: Bool { state == .enabled }

    private static let registeredPathKey = "launchAtLoginRegisteredPath"

    static func apply(_ enabled: Bool) {
        let service = SMAppService.mainApp
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        do {
            if enabled, service.status == .enabled, AppInfo.isInstalledInApplications,
               UserDefaults.standard.string(forKey: registeredPathKey) != path {
                // Registered by another copy (e.g. build/ before install.sh): move it to the
                // installed one. A dev copy outside /Applications never takes it over. Register
                // again unconditionally: the status can still read .enabled right after unregister.
                try? service.unregister()
                try service.register()
                UserDefaults.standard.set(path, forKey: registeredPathKey)
                Log.info("launch at login: moved to \(path)")
            } else if enabled, service.status != .enabled {
                try service.register()
                UserDefaults.standard.set(path, forKey: registeredPathKey)
                Log.info("launch at login: registered \(path)")
            } else if !enabled, service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
                Log.info("launch at login: unregistered")
            }
        } catch {
            Log.error("launch at login (\(enabled)) failed: \(error.localizedDescription)")
        }
    }
}

enum Onboarding {
    private static let key = "onboardingComplete"

    static var isComplete: Bool { UserDefaults.standard.bool(forKey: key) }

    static func markComplete() { UserDefaults.standard.set(true, forKey: key) }
}

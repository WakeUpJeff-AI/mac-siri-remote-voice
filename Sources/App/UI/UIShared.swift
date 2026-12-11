//
//  UIShared.swift — small helpers shared by the UI module (main-thread hops, app lookup).
//
import AppKit
import UniformTypeIdentifiers

enum UIThread {
    /// Runs on the main thread, asynchronously when called from elsewhere.
    static func async(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    /// Runs on the main thread and returns its result (for protocol getters).
    static func sync<T>(_ block: () -> T) -> T {
        Thread.isMainThread ? block() : DispatchQueue.main.sync(execute: block)
    }
}

enum UIAppLookup {
    private static var iconCache: [String: NSImage] = [:]

    static func url(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func isInstalled(_ bundleID: String) -> Bool { url(for: bundleID) != nil }

    /// The app's real icon, or the generic app icon when it isn't installed.
    static func icon(for bundleID: String) -> NSImage {
        if let cached = iconCache[bundleID] { return cached }
        let image: NSImage
        if let url = url(for: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
            iconCache[bundleID] = image
        } else {
            image = NSWorkspace.shared.icon(for: .application)
        }
        return image
    }

    /// Display name of an installed app ("Google Chrome"), else nil.
    static func name(for bundleID: String) -> String? {
        guard let url = url(for: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// NSOpenPanel on /Applications → the chosen app's bundle id + name.
    static func pickApplication(message: String = "选择一个 App") -> AppRef? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "无法读取这个 App 的标识（Bundle ID）"
            alert.informativeText = url.lastPathComponent
            alert.runModal()
            return nil
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return AppRef(bundleID: id, name: name)
    }
}

/// Which build is running and from where (menu + Settings show it).
enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    /// "Siri Remote Voice 1.2.0 (build 15)"
    static var versionLine: String { "Siri Remote Voice \(version)（build \(build)）" }

    /// Running from /Applications (or ~/Applications). Login items and the permissions the user
    /// granted belong to the copy that's installed there (install.sh).
    static var isInstalledInApplications: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    static let notInApplicationsHint = "这个副本不在「应用程序」文件夹里运行（\(Bundle.main.bundlePath)）。开机自动启动会指向它；请运行仓库里的 ./install.sh 安装后，从「应用程序」打开 Siri Remote Voice。"
}

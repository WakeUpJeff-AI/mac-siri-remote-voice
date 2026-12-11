//
//  Stores.swift — settings / history persistence, logging.
//  Files live in ~/Library/Application Support/io.github.wakeupjeff-ai.siri-remote-voice/ with
//  0600 permissions. The API key is not among them (APIKeyStore: Keychain).
//
import AppKit
import Foundation
import os

enum Log {
    private static let logger = Logger(subsystem: "io.github.wakeupjeff-ai.siri-remote-voice", category: "app")
    /// Never pass API keys or transcript text here.
    static func info(_ message: String) { logger.info("\(message, privacy: .public)") }
    static func error(_ message: String) { logger.error("\(message, privacy: .public)") }
}

enum AppFiles {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("io.github.wakeupjeff-ai.siri-remote-voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func writePrivate(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.error("write \(url.lastPathComponent) failed: \(error.localizedDescription)")
        }
    }
}

enum SettingsStore {
    static var url: URL { AppFiles.directory.appendingPathComponent("settings.json") }

    static func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url) else {
            // First launch: the app wheel starts with the suggested apps that are installed here.
            var settings = AppSettings()
            settings.wheelApps = InstalledDefaults.wheelApps()
            return settings
        }
        return AppSettings.decode(data)
    }

    static func save(_ settings: AppSettings) {
        AppFiles.writePrivate(settings.encoded(), to: url)
    }
}

/// Defaults that depend on what is installed on this Mac.
enum InstalledDefaults {
    /// DefaultBindings.wheelCandidates that exist here; never empty (falls back to the system apps).
    static func wheelApps() -> [AppRef] {
        let installed = DefaultBindings.wheelCandidates.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
        }
        return installed.isEmpty ? DefaultBindings.wheelApps : installed
    }
}

enum HistoryStore {
    static var url: URL { AppFiles.directory.appendingPathComponent("history.json") }

    static func load() -> [TranscriptEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([TranscriptEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [TranscriptEntry]) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        AppFiles.writePrivate((try? e.encode(entries)) ?? Data("[]".utf8), to: url)
    }
}

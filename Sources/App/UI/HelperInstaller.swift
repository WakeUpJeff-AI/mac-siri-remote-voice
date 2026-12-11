//
//  HelperInstaller.swift — install / uninstall the root capture helper from Settings.
//
//  Security: one NSAppleScript "do shell script … with administrator privileges" per action.
//  The shell command is assembled only from the constants below; the only variable parts are
//  the bundled helper's path (validated: absolute, inside this app bundle, no quote/backslash/
//  control characters, executable) and getuid() (an integer). Mirrors scripts/install-helper.sh.
//
import Foundation

enum HelperInstaller {
    static let label = "io.github.wakeupjeff-ai.siri-remote-voice.helper"
    static let destination = "/Library/PrivilegedHelperTools/io.github.wakeupjeff-ai.siri-remote-voice.helper"
    static let plistPath = "/Library/LaunchDaemons/io.github.wakeupjeff-ai.siri-remote-voice.helper.plist"
    static let dataDirectory = "/var/db/mac-siri-remote-voice"
    static let socketPath = "/var/run/mac-siri-remote-voice.sock"
    static let logPath = "/var/log/mac-siri-remote-voice-helper.log"

    enum Outcome {
        case success
        case cancelled
        case failed(String)
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: destination) && FileManager.default.fileExists(atPath: plistPath)
    }

    private static let queue = DispatchQueue(label: "io.github.wakeupjeff-ai.siri-remote-voice.helper-installer")

    static func install(completion: @escaping (Outcome) -> Void) {
        let command: String
        do {
            command = try installCommand(helperPath: bundledHelperPath(), uid: getuid())
        } catch {
            completion(.failed(error.localizedDescription))
            return
        }
        run(command, completion: completion)
    }

    static func uninstall(completion: @escaping (Outcome) -> Void) {
        run(uninstallCommand(), completion: completion)
    }

    // MARK: Command construction (pure, constants only)

    struct InstallerError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func bundledHelperPath() throws -> String {
        guard let url = Bundle.main.url(forResource: "srv-helper", withExtension: nil) else {
            throw InstallerError("App 里找不到 srv-helper，请重新构建 App（./build.sh）")
        }
        let path = url.resolvingSymlinksInPath().path
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(bundlePath + "/"), isSafePath(path),
              FileManager.default.isExecutableFile(atPath: path) else {
            throw InstallerError("srv-helper 的路径不安全或不可执行：\(path)")
        }
        return path
    }

    /// Absolute path made of printable characters, without quotes, backslashes or newlines,
    /// so it can be single-quoted for the shell and embedded in an AppleScript string literal.
    static func isSafePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.isEmpty else { return false }
        for scalar in path.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar == "'" || scalar == "\"" || scalar == "\\" || scalar == "`" { return false }
        }
        return true
    }

    static func launchdPlist(uid: uid_t) -> String {
        // Same content as scripts/install-helper.sh, on one line.
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
            + "<plist version=\"1.0\"><dict>"
            + "<key>Label</key><string>\(label)</string>"
            + "<key>ProgramArguments</key><array><string>\(destination)</string>"
            + "<string>--allow-uid</string><string>\(uid)</string></array>"
            + "<key>RunAtLoad</key><true/>"
            + "<key>KeepAlive</key><true/>"
            + "<key>ProcessType</key><string>Adaptive</string>"
            + "<key>StandardErrorPath</key><string>\(logPath)</string>"
            + "</dict></plist>"
    }

    static func installCommand(helperPath: String, uid: uid_t) throws -> String {
        guard isSafePath(helperPath) else { throw InstallerError("srv-helper 的路径不安全") }
        guard uid != 0 else { throw InstallerError("请以普通用户身份运行 App") }
        let tmp = plistPath + ".tmp"
        return [
            "/bin/launchctl bootout system '\(plistPath)' 2>/dev/null; true",
            "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/usr/bin/install -m 755 -o root -g wheel '\(helperPath)' '\(destination)'",
            "/usr/bin/printf '%s\\n' '\(launchdPlist(uid: uid))' > '\(tmp)'",
            "/usr/sbin/chown root:wheel '\(tmp)'",
            "/bin/chmod 644 '\(tmp)'",
            "/bin/mv -f '\(tmp)' '\(plistPath)'",
            "{ /bin/launchctl bootstrap system '\(plistPath)' || { /bin/sleep 1; /bin/launchctl bootstrap system '\(plistPath)'; }; }",
        ].joined(separator: " && ")
    }

    static func uninstallCommand() -> String {
        [
            "/bin/launchctl bootout system '\(plistPath)' 2>/dev/null",
            "/bin/rm -f '\(plistPath)' '\(destination)' '\(socketPath)'",
            "/bin/rm -f '\(logPath)'",
            "/bin/rm -rf '\(dataDirectory)'",
        ].joined(separator: "; ")
    }

    /// AppleScript string literal for `s` (escapes backslash and double quote).
    static func appleScriptLiteral(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func appleScriptSource(for command: String) -> String {
        "do shell script \(appleScriptLiteral(command)) with administrator privileges"
    }

    // MARK: Execution

    private static func run(_ command: String, completion: @escaping (Outcome) -> Void) {
        let source = appleScriptSource(for: command)
        queue.async {
            var errorInfo: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&errorInfo)
            let outcome: Outcome
            if let errorInfo {
                let code = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
                let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "未知错误"
                if code == -128 {
                    outcome = .cancelled
                } else {
                    Log.error("helper installer failed (\(code)): \(message)")
                    outcome = .failed(message)
                }
            } else {
                outcome = .success
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }
}

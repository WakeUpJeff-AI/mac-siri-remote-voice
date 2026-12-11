//
//  srv-helper — the root capture helper for Siri Remote Voice.
//
//  Runs as a LaunchDaemon. While the menu bar app is connected to its socket it:
//    1. turns on the Bluetooth HCI debug traces PacketLogger needs (remembering the old state),
//    2. runs Apple's PacketLogger (signature-checked) into a root-only file,
//    3. extracts ONLY the Siri Remote's voice frames and sends them to the app.
//  10 s after the last client leaves, it stops, deletes the capture and restores the traces.
//  See docs/SECURITY.md for the threat model.
//  Idle cost: nothing runs while no client is connected (sockets and timers are event-driven);
//  while capturing, the tail thread sleeps until PacketLogger writes (FileFollower).
//
import Foundation
import Security

// MARK: - Constants

// PacketLogger is installed by drag-and-drop, so /Applications/PacketLogger.app is writable by
// the user. Root never executes it in place: each capture start copies the bundle into a
// root-only directory, verifies the COPY's Apple signature, and only ever runs the copy
// (also for rotation and crash restarts), so a swapped file can't be executed as root.
let sourcePacketLoggerApp = "/Applications/PacketLogger.app"
let workDirectory = "/var/db/mac-siri-remote-voice"
let trustedPacketLoggerApp = workDirectory + "/bin/PacketLogger.app"
let packetLoggerPath = trustedPacketLoggerApp + "/Contents/Resources/packetlogger"
let packetLoggerAppRequirement = "anchor apple and identifier \"com.apple.PacketLogger\""
let packetLoggerRequirement = "anchor apple and identifier \"com.apple.packetlogger\""
let capturePath = workDirectory + "/live.pklg"
let debugDomain = "/Library/Preferences/com.apple.MobileBluetooth.debug"
let debugBackupPath = workDirectory + "/bt-debug-backup.plist"
let debugMarkerPath = workDirectory + "/bt-debug-state"      // "absent" | "present" while traces are ours
let rotateBytes: UInt64 = 64 * 1024 * 1024
let idleStopSeconds: Double = 10
let maxClients = 4

/// launchd appends this process's stderr to the log file forever. Start over once it passes
/// 1 MB (checked at start-up and at each capture start), so the log can't grow without bound.
func capLogSize() {
    var info = stat()
    guard fstat(STDERR_FILENO, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
          info.st_size > 1_048_576 else { return }
    _ = ftruncate(STDERR_FILENO, 0)
    _ = lseek(STDERR_FILENO, 0, SEEK_SET)
}

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("[srv-helper \(stamp)] \(message)\n".utf8))
}

// MARK: - Arguments

var allowedUID: uid_t?
do {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--allow-uid"), i + 1 < args.count, let uid = UInt32(args[i + 1]) {
        allowedUID = uid
    }
}
guard getuid() == 0 else { log("must run as root"); exit(1) }
guard let allowedUID, allowedUID != 0 else { log("missing --allow-uid <non-root uid>"); exit(2) }

// MARK: - Process helpers

@discardableResult
func run(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { log("cannot run \(path): \(error)"); return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

func signatureIsValid(_ path: String, requirement text: String) -> Bool {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
          let code,
          SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
          let requirement else { return false }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
    return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
}

func bundleSize(_ path: String) -> UInt64 {
    var total: UInt64 = 0
    guard let e = FileManager.default.enumerator(atPath: path) else { return .max }
    for case let item as String in e {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path + "/" + item)
        total += (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        if total > 64 * 1024 * 1024 { return total }
    }
    return total
}

/// Copies PacketLogger.app into the root-only work directory and verifies the copy.
/// Returns false (and leaves no copy) if anything is off.
func prepareTrustedPacketLogger() -> Bool {
    let fm = FileManager.default
    let binDirectory = workDirectory + "/bin"
    // Cheap early rejection before copying a user-writable tree as root (the post-copy check
    // below is the one that decides). PacketLogger.app is ~3 MB; refuse anything huge.
    guard signatureIsValid(sourcePacketLoggerApp, requirement: packetLoggerAppRequirement),
          bundleSize(sourcePacketLoggerApp) < 64 * 1024 * 1024 else { return false }
    try? fm.removeItem(atPath: binDirectory)
    guard (try? fm.createDirectory(atPath: binDirectory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700, .ownerAccountID: 0])) != nil,
          run("/usr/bin/ditto", ["--norsrc", sourcePacketLoggerApp, trustedPacketLoggerApp]) == 0,
          run("/usr/sbin/chown", ["-R", "root:wheel", trustedPacketLoggerApp]) == 0,
          run("/bin/chmod", ["-R", "go-w", trustedPacketLoggerApp]) == 0,
          signatureIsValid(trustedPacketLoggerApp, requirement: packetLoggerAppRequirement),
          signatureIsValid(packetLoggerPath, requirement: packetLoggerRequirement) else {
        try? fm.removeItem(atPath: binDirectory)
        return false
    }
    return true
}

// MARK: - Bluetooth debug traces

enum DebugTraces {
    /// Returns false if the original settings could not be backed up (then nothing is changed).
    @discardableResult
    static func enable() -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: debugMarkerPath) {
            if fm.fileExists(atPath: debugDomain + ".plist") {
                try? fm.removeItem(atPath: debugBackupPath)
                guard (try? fm.copyItem(atPath: debugDomain + ".plist", toPath: debugBackupPath)) != nil else {
                    log("cannot back up \(debugDomain).plist — not touching Bluetooth debug settings")
                    return false
                }
                write(debugMarkerPath, "present")
            } else {
                write(debugMarkerPath, "absent")
            }
        }
        run("/usr/bin/defaults", ["write", debugDomain, "HCITraces", "-dict",
                                  "StackDebugEnabled", "-bool", "true",
                                  "HCILiveTraces", "-bool", "true",
                                  "HCIFileTraces", "-bool", "true",
                                  "RawAudioTrace", "-bool", "true",
                                  "HIDTrace", "-bool", "true",
                                  "HCISkipAuth", "-bool", "true"])
        run("/usr/bin/killall", ["-30", "bluetoothd"])   // reload debug config without disconnecting
        log("HCI debug traces enabled")
        return true
    }

    /// Put the domain back exactly as it was before we touched it. Safe to call repeatedly.
    static func restore() {
        let fm = FileManager.default
        guard let marker = try? String(contentsOfFile: debugMarkerPath, encoding: .utf8) else { return }
        run("/usr/bin/defaults", ["delete", debugDomain])
        if marker.hasPrefix("present"), fm.fileExists(atPath: debugBackupPath) {
            run("/usr/bin/defaults", ["import", debugDomain, debugBackupPath])
        }
        run("/usr/bin/killall", ["-30", "bluetoothd"])
        try? fm.removeItem(atPath: debugBackupPath)
        try? fm.removeItem(atPath: debugMarkerPath)
        log("HCI debug traces restored (\(marker.trimmingCharacters(in: .whitespacesAndNewlines)))")
    }

    private static func write(_ path: String, _ text: String) {
        if !FileManager.default.createFile(atPath: path, contents: Data(text.utf8),
                                           attributes: [.posixPermissions: 0o600]) {
            log("WARNING: cannot write \(path); Bluetooth debug settings may not be restored")
        }
    }
}

// MARK: - Clients

/// All mutable state lives on this queue.
let queue = DispatchQueue(label: "srv-helper")

final class Client {
    let fd: Int32
    let source: DispatchSourceRead
    var dropped = 0
    init(fd: Int32, source: DispatchSourceRead) { self.fd = fd; self.source = source }
}

var clients: [Int32: Client] = [:]
var idleTimer: DispatchSourceTimer?

func broadcast(_ data: Data) {
    for client in clients.values {
        let written = data.withUnsafeBytes { send(client.fd, $0.baseAddress, data.count, 0) }
        if written < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK {
                client.dropped += 1                    // slow client: drop rather than block capture
            } else {
                disconnect(client.fd)
            }
        } else if written < data.count {
            disconnect(client.fd)                      // partial write would desync framing
        }
    }
}

func disconnect(_ fd: Int32) {
    guard let client = clients.removeValue(forKey: fd) else { return }
    client.source.cancel()
    log("client \(fd) disconnected (\(clients.count) left, dropped \(client.dropped) frames)")
    if clients.isEmpty { scheduleIdleStop() }
}

func scheduleIdleStop() {
    idleTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + idleStopSeconds)
    timer.setEventHandler {
        idleTimer = nil
        if clients.isEmpty { Capture.stop() }
    }
    timer.resume()
    idleTimer = timer
}

func accept(on listenFD: Int32) {
    let fd = Darwin.accept(listenFD, nil, nil)
    guard fd >= 0 else { return }
    var uid: uid_t = 0, gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == allowedUID, clients.count < maxClients else {
        log("rejected connection (uid \(uid))")
        close(fd)
        return
    }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler {
        var scratch = [UInt8](repeating: 0, count: 512)   // client bytes are read and ignored
        let n = read(fd, &scratch, scratch.count)
        if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) { disconnect(fd) }
    }
    source.setCancelHandler { close(fd) }
    clients[fd] = Client(fd: fd, source: source)
    source.resume()
    idleTimer?.cancel()
    idleTimer = nil
    log("client \(fd) connected (\(clients.count) total)")

    let hello = HelperProtocol.encode(.hello(version: HelperProtocol.version))
    _ = hello.withUnsafeBytes { send(fd, $0.baseAddress, hello.count, 0) }
    Capture.start()
    let status = HelperProtocol.encode(.status(state: Capture.state, detail: Capture.detail))
    _ = status.withUnsafeBytes { send(fd, $0.baseAddress, status.count, 0) }
}

// MARK: - Capture

enum Capture {
    static var process: Process?
    static var tailThreadGeneration = 0
    static var state = "idle"
    static var detail = ""
    static var restartAttempts = 0
    /// Bumped on every start()/stop(); delayed retries from an older session do nothing.
    static var session = 0

    static func setState(_ newState: String, _ newDetail: String) {
        state = newState
        detail = newDetail
        log("state \(newState) \(newDetail)")
        broadcast(HelperProtocol.encode(.status(state: newState, detail: newDetail)))
    }

    static func start() {
        guard process == nil else { return }
        session += 1
        capLogSize()
        guard FileManager.default.fileExists(atPath: sourcePacketLoggerApp) else {
            setState("error", "PacketLogger 没有安装在「应用程序」里")
            return
        }
        guard prepareTrustedPacketLogger() else {
            setState("error", "PacketLogger 签名校验失败，拒绝运行")
            return
        }
        guard DebugTraces.enable() else {
            setState("error", "无法备份蓝牙调试设置，已停止")
            return
        }
        launchPacketLogger()
    }

    static func launchPacketLogger() {
        try? FileManager.default.removeItem(atPath: capturePath)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: packetLoggerPath)
        p.arguments = ["convert", "-o", capturePath]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { finished in
            queue.async {
                guard process === finished else { return }       // stopped or rotated on purpose
                process = nil
                guard !clients.isEmpty else { return }
                restartAttempts += 1
                setState("error", "PacketLogger 意外退出（第 \(restartAttempts) 次），正在重启")
                let delay = min(30.0, Double(restartAttempts) * 2)
                let token = session
                queue.asyncAfter(deadline: .now() + delay) {
                    if token == session && process == nil && !clients.isEmpty { launchPacketLogger() }
                }
            }
        }
        do {
            try p.run()
        } catch {
            setState("error", "无法启动 PacketLogger：\(error.localizedDescription)")
            restartAttempts += 1
            let delay = min(30.0, Double(restartAttempts) * 2)
            let token = session
            queue.asyncAfter(deadline: .now() + delay) {
                if token == session && process == nil && !clients.isEmpty { launchPacketLogger() }
            }
            return
        }
        process = p
        tailThreadGeneration += 1
        startTail(generation: tailThreadGeneration)
    }

    static func stop() {
        session += 1
        let p = process
        process = nil
        tailThreadGeneration += 1                                 // tells the tail thread to exit
        if let p, p.isRunning { p.terminate() }
        try? FileManager.default.removeItem(atPath: capturePath)
        try? FileManager.default.removeItem(atPath: workDirectory + "/bin")
        DebugTraces.restore()
        restartAttempts = 0
        if state != "idle" { setState("idle", "") }
    }

    static func rotate() {
        guard let p = process else { return }
        log("rotating capture file")
        process = nil
        if p.isRunning { p.terminate() }
        launchPacketLogger()
    }

    /// Tails the capture on its own thread; frames go out on `queue`.
    static func startTail(generation: Int) {
        let thread = Thread {
            // Wait for PacketLogger to create the file.
            var fd: Int32 = -1
            for _ in 0..<200 {
                if queue.sync(execute: { tailThreadGeneration }) != generation { return }
                fd = open(capturePath, O_RDONLY)
                if fd >= 0 { break }
                usleep(50_000)
            }
            guard fd >= 0 else {
                queue.async {
                    guard tailThreadGeneration == generation else { return }
                    setState("error", "PacketLogger 没有开始写抓包文件")
                    if let p = process, p.isRunning { p.terminate() }   // restart path takes over
                }
                return
            }
            defer { close(fd) }
            queue.async {
                if tailThreadGeneration == generation { restartAttempts = 0; setState("capturing", "") }
            }

            // Event-driven: the thread sleeps in the kernel until PacketLogger writes (no polling),
            // and reads unrelated Bluetooth traffic in small batches while no voice is flowing.
            let extractor = PklgVoiceExtractor()
            var total: UInt64 = 0
            FileFollower.follow(fileDescriptor: fd, isCurrent: {
                queue.sync { tailThreadGeneration } == generation
            }, onData: { data in
                total += UInt64(data.count)
                let frames = extractor.ingest(data)
                let corrupted = extractor.corruptions > 0
                let current = queue.sync { () -> Bool in
                    guard tailThreadGeneration == generation else { return false }
                    for frame in frames { broadcast(HelperProtocol.encode(frame: frame)) }
                    if corrupted { log("capture stream corrupt — starting a fresh file") }
                    if total > rotateBytes || corrupted { rotate() }
                    return true
                }
                if !current { return .stop }
                return frames.isEmpty ? .unrelated : .wanted
            })
        }
        thread.name = "capture-tail"
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}

// MARK: - Start-up

umask(0o077)
capLogSize()
let dirAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700, .ownerAccountID: 0]
try? FileManager.default.createDirectory(atPath: workDirectory, withIntermediateDirectories: true,
                                         attributes: dirAttributes)
_ = chmod(workDirectory, 0o700)
try? FileManager.default.removeItem(atPath: capturePath)
DebugTraces.restore()                 // a crash last time may have left the traces on

signal(SIGPIPE, SIG_IGN)
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
    source.setEventHandler {
        log("signal \(sig): shutting down")
        Capture.stop()
        unlink(HelperProtocol.socketPath)
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

unlink(HelperProtocol.socketPath)
let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
guard listenFD >= 0 else { log("socket() failed: \(errno)"); exit(1) }
var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(HelperProtocol.socketPath.utf8)
withUnsafeMutableBytes(of: &address.sun_path) { raw in
    for (i, b) in pathBytes.prefix(raw.count - 1).enumerated() { raw[i] = b }
}
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard bound == 0 else { log("bind() failed: \(errno)"); exit(1) }
chmod(HelperProtocol.socketPath, 0o666)       // access is decided per peer by getpeereid
guard listen(listenFD, 8) == 0 else { log("listen() failed: \(errno)"); exit(1) }

let acceptSource = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
acceptSource.setEventHandler { accept(on: listenFD) }
acceptSource.resume()

log("ready, serving uid \(allowedUID) on \(HelperProtocol.socketPath)")
dispatchMain()

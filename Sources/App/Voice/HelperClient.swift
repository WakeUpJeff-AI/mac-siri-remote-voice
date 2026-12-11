//
//  HelperClient.swift — connects to the root capture helper's unix socket and streams its
//  messages to the main thread. Being connected is what tells the helper to capture; closing the
//  socket lets it stop (10 s later). While enabled it reconnects: 2 s after a normal disconnect,
//  with exponential backoff (2…30 s) while the socket is missing (helper not installed), when the
//  helper refuses us or can't be reached, and after 30 s on a protocol-version mismatch.
//  start() always tries at once, so installing the helper from Settings connects immediately.
//
//  The socket is read on a private serial queue; status and frame batches hop to main and are
//  dropped there if start()/stop() was called since (connection generation), so a late
//  `.capturing` can't overwrite the paused state.
//  The helper must be root: the peer's UID is checked with getpeereid before anything is trusted.
//
import Foundation

struct HelperVoiceFrame {
    let sequence: UInt16
    let opus: Data
}

final class HelperClient {
    /// Main thread.
    var onStatus: (HelperStatus) -> Void = { _ in }
    /// Main thread, one batch per socket read.
    var onFrames: ([HelperVoiceFrame]) -> Void = { _ in }

    static let retryInterval: TimeInterval = 2
    static let incompatibleRetryInterval: TimeInterval = 30

    private let socketPath: String
    private let queue = DispatchQueue(label: "io.github.wakeupjeff-ai.siri-remote-voice.helper-client")
    /// Main thread only: bumped by start()/stop(); callbacks from older generations are dropped.
    private var mainGeneration = 0
    // Everything below is touched only on `queue`.
    private var enabled = false
    private var generation = 0
    private var backoff = ReconnectBackoff(initial: HelperClient.retryInterval,
                                           maximum: HelperClient.incompatibleRetryInterval)
    /// Separate backoff for "helper not installed", so an app without the helper wakes up twice a
    /// minute instead of every 2 s.
    private var missingBackoff = ReconnectBackoff(initial: HelperClient.retryInterval,
                                                  maximum: HelperClient.incompatibleRetryInterval)
    private var source: DispatchSourceRead?
    private var decoder = HelperProtocol.Decoder()
    private var gotHello = false
    private var incompatible = false
    private var lastStatus: HelperStatus?

    init(socketPath: String = HelperProtocol.socketPath) {
        self.socketPath = socketPath
    }

    /// Main thread. Also forces an immediate reconnect attempt (e.g. after a version mismatch).
    func start() {
        mainGeneration += 1
        let g = mainGeneration
        queue.async {
            self.enabled = true
            self.generation = g
            self.lastStatus = nil
            self.backoff.reset()
            self.missingBackoff.reset()
            self.disconnect()
            self.connect()
        }
    }

    /// Main thread.
    func stop() {
        mainGeneration += 1
        let g = mainGeneration
        queue.async {
            self.enabled = false
            self.generation = g
            self.disconnect()
        }
    }

    var socketExists: Bool { FileManager.default.fileExists(atPath: socketPath) }

    // MARK: queue only

    /// Logged once per change, never repeated per retry.
    private func publish(_ status: HelperStatus) {
        guard status != lastStatus else { return }
        lastStatus = status
        Log.info("helper: \(status)")
        let g = generation
        DispatchQueue.main.async {
            guard g == self.mainGeneration else { return }
            self.onStatus(status)
        }
    }

    private enum RetryKind { case fixed, backoff, missing, incompatible }

    private func scheduleRetry(_ kind: RetryKind) {
        let delay: TimeInterval
        switch kind {
        case .fixed: delay = Self.retryInterval
        case .backoff: delay = backoff.next()
        case .missing: delay = missingBackoff.next()
        case .incompatible: delay = Self.incompatibleRetryInterval
        }
        let g = generation
        queue.asyncAfter(deadline: .now() + delay) {
            guard self.enabled, self.generation == g, self.source == nil else { return }
            self.connect()
        }
    }

    private func connect() {
        guard enabled, source == nil else { return }
        guard socketExists else {
            publish(.notInstalled)
            return scheduleRetry(.missing)
        }
        missingBackoff.reset()
        if lastStatus == nil || lastStatus == .notInstalled { publish(.connecting) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            publish(.error("无法创建套接字"))
            return scheduleRetry(.backoff)
        }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < capacity else {
            close(fd)
            publish(.error("套接字路径太长"))
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let code = errno
            close(fd)
            publish(.error(code == ECONNREFUSED ? "采集助手没有运行" : "连不上采集助手（\(code)）"))
            return scheduleRetry(.backoff)
        }

        // Only a root-owned peer is the real helper.
        var peerUID: uid_t = 0, peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == 0 else {
            close(fd)
            publish(.error("采集助手身份校验失败（不是 root）"))
            return scheduleRetry(.backoff)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        decoder = HelperProtocol.Decoder()
        gotHello = false
        incompatible = false
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        readSource.setEventHandler { [weak self] in self?.readAvailable(fd) }
        readSource.setCancelHandler { close(fd) }
        source = readSource
        readSource.resume()
    }

    private func disconnect() {
        source?.cancel()
        source = nil
    }

    private func readAvailable(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var frames: [HelperVoiceFrame] = []
        var closed = false
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                for message in decoder.feed(Data(buffer[0..<n])) { handle(message, into: &frames) }
                continue
            }
            if n < 0 && (errno == EAGAIN || errno == EINTR) { break }
            closed = true                                   // EOF or a real error
            break
        }
        if !frames.isEmpty {
            let batch = frames
            let g = generation
            DispatchQueue.main.async {
                guard g == self.mainGeneration else { return }
                self.onFrames(batch)
            }
        }
        if incompatible {
            // Stay disconnected so the helper stops capturing; keep the error status.
            disconnect()
            if enabled { scheduleRetry(.incompatible) }
        } else if closed {
            disconnect()
            guard enabled else { return }
            if gotHello {
                publish(.connecting)
                scheduleRetry(.fixed)
            } else {
                // Closed before saying hello: the helper refused us (wrong user / too many clients).
                publish(.error("采集助手拒绝了连接"))
                scheduleRetry(.backoff)
            }
        }
    }

    private func handle(_ message: HelperProtocol.Message, into frames: inout [HelperVoiceFrame]) {
        switch message {
        case .hello(let version):
            gotHello = true
            if version == HelperProtocol.version {
                backoff.reset()
            } else if !incompatible {
                incompatible = true
                Log.error("helper: protocol version \(version), expected \(HelperProtocol.version)")
                publish(.error("采集助手版本不匹配，请重新安装"))
            }
        case .status(let state, let detail):
            guard !incompatible else { return }
            switch state {
            case "capturing": publish(.capturing)
            case "idle": publish(.idle)
            case "error": publish(.error(detail.isEmpty ? "采集助手出错" : detail))
            default: break
            }
        case .voiceFrame(let sequence, _, let opus):
            guard !incompatible else { return }
            frames.append(HelperVoiceFrame(sequence: sequence, opus: opus))
        }
    }
}

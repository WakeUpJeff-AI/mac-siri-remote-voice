//
//  VoiceController.swift — hold Siri to talk: helper socket → Opus decode → OpenAI → paste.
//
//  Timing rules (grace after release, 60 s cap, no-audio, too-short) live in
//  SRVCore/Voice/RecordingSession.swift; this class wires them to the helper, HUD and sounds.
//  Everything here runs on the main thread. Never log transcript text or the API key.
//
//  Idle cost: being connected to the helper is what makes it capture ALL Bluetooth traffic.
//  By default the connection is kept whenever voice is not paused, so a hold works at once.
//  With the setting `pauseCaptureWhenRemoteAway` the connection is kept only while the remote is
//  connected (or gone for less than `remoteAwayLinger`): nothing is captured while it sleeps, at
//  the price of a possibly clipped first take after it wakes (the helper needs a moment to start).
//
import AppKit
import Combine

final class VoiceController: VoiceControlling {
    private let state: AppState
    private let helper = HelperClient()

    private struct Recording {
        var session: RecordingSession
        let utterance: VoiceUtterance
        var peakSinceTick: Float = 0
        var displayLevel: Float = 0
        var showingNoAudio = false
    }
    private var recording: Recording?
    private var timer: Timer?
    private var pendingTranscriptions = 0
    /// Fallback for "paste last" when history is turned off.
    private var lastDelivered: String?
    private var errorReset: DispatchWorkItem?
    /// helper.start() is in effect (not stopped since).
    private var helperRunning = false
    private var awayWork: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []
    /// How long after the remote disconnects the capture keeps running (rides out short drops).
    static let remoteAwayLinger: TimeInterval = 60

    private static let limitMessage = "已到遥控器 60 秒上限，已自动结束。再按住 Siri 键继续说。"

    init(state: AppState) {
        self.state = state
        helper.onStatus = { [weak self] status in
            guard let self, self.state.captureEnabled else { return }   // paused: keep .idle
            self.state.helperStatus = status
        }
        helper.onFrames = { [weak self] frames in self?.receive(frames) }
        // @Published delivers before the property is set: pass the new value along.
        state.$remoteConnected
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] connected in self?.updateHelperConnection(remoteConnected: connected) }
            .store(in: &cancellables)
        state.$settings
            .map(\.pauseCaptureWhenRemoteAway)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] pause in self?.updateHelperConnection(pauseWhenAway: pause) }
            .store(in: &cancellables)
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var settings: AppSettings { state.settings }

    // MARK: VoiceControlling

    func beginHold() {
        if let previous = recording {
            guard !previous.session.isHeld else { return }
            // Pressed again during the previous hold's grace period: close that one now.
            recording = nil
            stopTimer()
            finish(previous, reason: .released)
        }
        guard state.captureEnabled else {
            return fail("语音已暂停：请在菜单栏里恢复语音")
        }
        guard let utterance = VoiceUtterance() else {
            return fail("无法创建 Opus 解码器")
        }
        errorReset?.cancel()
        if state.wheel?.isOpen == true { state.wheel?.close() }   // talking, not picking an app
        recording = Recording(session: RecordingSession(startedAt: now), utterance: utterance)
        state.voiceState = .recording(startedAt: Date())
        play("Tink")
        state.hud?.showRecording(elapsed: 0, level: 0, warning: nil)
        startTimer()
        Log.info("voice: recording started (helper \(String(describing: state.helperStatus)))")
    }

    func endHold() {
        guard recording != nil else { return }
        recording?.session.release(at: now)     // mutate in place (Recording is a struct)
        play("Purr")
    }

    func pasteLastTranscript() {
        // A take still in its grace period (e.g. the first press of a Siri double-press) is
        // closed first so the paste gets normal feedback.
        if let previous = recording, !previous.session.isHeld {
            // Same as beginHold: a real take is still transcribed, a too-short one is dropped
            // (finish hides the capsule / restores the right voiceState).
            recording = nil
            stopTimer()
            finish(previous, reason: .released)
        }
        // Newest first: lastDelivered is current even when history is turned off.
        guard let text = lastDelivered ?? state.lastTranscript else {
            state.hud?.showToast("还没有可以粘贴的转写结果", systemImage: "doc.on.clipboard")
            return
        }
        deliver(text, seconds: nil)
    }

    func setCaptureEnabled(_ enabled: Bool) {
        state.captureEnabled = enabled
        awayWork?.cancel()
        awayWork = nil
        if enabled {
            if state.remoteConnected || !settings.pauseCaptureWhenRemoteAway {
                helperRunning = true
                helper.start()          // also forces an immediate reconnect
            } else {
                helperRunning = false
                helper.stop()
                state.helperStatus = helper.socketExists ? .idle : .notInstalled
            }
        } else {
            helperRunning = false
            helper.stop()
            if recording != nil {
                stopTimer()
                recording = nil
                state.hud?.hide()
                state.voiceState = .idle
            }
            state.helperStatus = helper.socketExists ? .idle : .notInstalled
        }
        Log.info("voice: capture \(enabled ? "enabled" : "paused")")
    }

    func refreshHelperPresence() {
        guard state.captureEnabled else { return }
        if helperRunning {
            // Installed from Terminal while the client was backing off: connect now.
            if state.helperStatus == .notInstalled, helper.socketExists { helper.start() }
        } else {
            let status: HelperStatus = helper.socketExists ? .idle : .notInstalled
            if state.helperStatus != status { state.helperStatus = status }
        }
    }

    // MARK: Helper connection (only while the remote is around)

    private func updateHelperConnection(remoteConnected: Bool? = nil, pauseWhenAway: Bool? = nil) {
        guard state.captureEnabled else { return }
        let connected = remoteConnected ?? state.remoteConnected
        let pause = pauseWhenAway ?? settings.pauseCaptureWhenRemoteAway
        if connected || !pause {
            awayWork?.cancel()
            awayWork = nil
            guard !helperRunning else { return }
            helperRunning = true
            helper.start()
            Log.info("voice: remote here, connecting to the helper")
        } else if helperRunning, awayWork == nil {
            let work = DispatchWorkItem { [weak self] in self?.standDown() }
            awayWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.remoteAwayLinger, execute: work)
        }
    }

    /// The remote has been away for `remoteAwayLinger`: let the helper stop capturing.
    private func standDown() {
        awayWork = nil
        guard helperRunning, state.captureEnabled, !state.remoteConnected,
              settings.pauseCaptureWhenRemoteAway else { return }
        helperRunning = false
        helper.stop()
        state.helperStatus = helper.socketExists ? .idle : .notInstalled
        Log.info("voice: remote away, capture paused")
    }

    // MARK: Recording

    private func receive(_ frames: [HelperVoiceFrame]) {
        guard var rec = recording else { return }
        let t = now
        for frame in frames where rec.session.frameArrived(at: t) {
            if let level = rec.utterance.append(sequence: frame.sequence, opus: frame.opus) {
                rec.peakSinceTick = max(rec.peakSinceTick, level)
            }
        }
        recording = rec
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard var rec = recording else { return stopTimer() }
        let t = now
        let event = rec.session.tick(at: t)
        rec.displayLevel = max(rec.peakSinceTick, rec.displayLevel * 0.6)
        rec.peakSinceTick = 0

        switch event {
        case .noAudio:
            rec.showingNoAudio = true
            recording = rec
            Log.info("voice: no audio frames 1.5 s after press")
            play("Basso")
            state.hud?.showError(noAudioMessage())
            return
        case .finish(let reason):
            recording = nil
            stopTimer()
            finish(rec, reason: reason)
            return
        case nil:
            break
        }
        if rec.session.frameCount > 0 { rec.showingNoAudio = false }
        recording = rec
        if rec.session.isHeld && !rec.showingNoAudio {
            state.hud?.showRecording(elapsed: rec.session.elapsed(at: t), level: rec.displayLevel,
                                     warning: rec.session.warningText(at: t, warnAt: settings.voice.warnAtSeconds))
        }
    }

    private func noAudioMessage() -> String {
        switch state.helperStatus {
        case .notInstalled: return "没收到语音：还没安装采集助手，请在设置里安装"
        case .connecting: return "没收到语音：正在连接采集助手，请稍后再试"
        case .error(let detail): return "没收到语音：采集助手出错（\(detail)）"
        case .idle: return "没收到语音：采集助手还没开始抓包，请几秒后再按"
        case .capturing:
            return state.remoteConnected
                ? "没收到语音：请确认遥控器是通过蓝牙连在这台 Mac 上"
                : "没收到语音：遥控器没有连接到这台 Mac"
        }
    }

    private func finish(_ rec: Recording, reason: RecordingSession.FinishReason) {
        let u = rec.utterance
        Log.info(String(format: "voice: finished (%@), %.1f s, %d frames, %d concealed, %d errors",
                        String(describing: reason), u.seconds, u.decoded, u.concealed, u.errors))

        if rec.session.shouldDiscard(audioSeconds: u.seconds) {
            if rec.showingNoAudio {
                setErrorState(noAudioMessage())
            } else if pendingTranscriptions > 0 {
                // Too short, but an earlier take is still being transcribed: keep showing that.
                state.voiceState = .transcribing
                state.hud?.showTranscribing()
            } else {
                // Too short (e.g. the first press of a Siri double-press): drop silently.
                state.hud?.hide()
                state.voiceState = .idle
            }
            return
        }

        let hitLimit: Bool
        switch reason {
        case .streamStopped(atLimit: true), .hardLimit: hitLimit = true
        default: hitLimit = false
        }
        transcribe(u.pcm, seconds: u.seconds, hitLimit: hitLimit)
    }

    // MARK: Transcription

    private func transcribe(_ pcm: [Int16], seconds: Double, hitLimit: Bool) {
        guard let key = APIKeyStore.readAPIKey() else {
            return fail("请先在设置里填入 OpenAI API key")
        }
        let wav = WavWriter.data(pcm, sampleRate: VoiceUtterance.sampleRate)
        let request: URLRequest
        do {
            request = try TranscriptionRequest.make(settings: settings.voice, apiKey: key, wav: wav)
        } catch {
            return fail(Transcriber.describe(error))
        }

        state.voiceState = .transcribing
        if hitLimit {
            play("Glass")
            // The capsule must leave the recording state first, or the HUD drops the toast.
            state.hud?.showTranscribing()
            state.hud?.showToast(Self.limitMessage, systemImage: "timer")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.recording == nil, self.state.voiceState == .transcribing else { return }
                self.state.hud?.showTranscribing()
            }
        } else {
            state.hud?.showTranscribing()
        }

        pendingTranscriptions += 1
        let started = Date()
        Transcriber.send(request) { [weak self] result in
            guard let self else { return }
            self.pendingTranscriptions -= 1
            let took = Date().timeIntervalSince(started)
            switch result {
            case .success(let text) where text.isEmpty:
                Log.info(String(format: "transcribe: empty result (%.1f s)", took))
                self.fail("没识别出文字")
            case .success(let text):
                Log.info(String(format: "transcribe: ok (%.1f s audio, %.1f s request)", seconds, took))
                self.deliver(text, seconds: seconds)
            case .failure(let error):
                Log.error(String(format: "transcribe: failed after %.1f s: %@", took, Self.logDescription(error)))
                self.fail(Transcriber.describe(error))
            }
        }
    }

    /// Error kind for the log only (no server message: it may echo part of the key).
    private static func logDescription(_ error: Error) -> String {
        if let failure = error as? TranscriptionRequest.Failure {
            if case .http(let status, _) = failure { return "HTTP \(status)" }
            return String(describing: failure)
        }
        if let urlError = error as? URLError { return "URLError \(urlError.code.rawValue)" }
        return "other"
    }

    // MARK: Delivery

    /// `seconds` nil = re-paste (no history entry).
    private func deliver(_ text: String, seconds: Double?) {
        let pasted = TextOutput.deliver(text, autoPaste: settings.voice.autoPaste,
                                        pressEnter: settings.voice.pressEnterAfterPaste)
        lastDelivered = text
        if let seconds { state.addTranscript(text, seconds: seconds) }
        // A new hold may have started while this one was transcribing: leave its HUD alone.
        guard recording == nil else { return }
        state.hud?.showResult(text, pasted: pasted)
        play("Pop")
        if pendingTranscriptions == 0 { state.voiceState = .idle }
    }

    private func fail(_ message: String) {
        // A new hold is recording: don't disturb it with an older take's error.
        guard recording == nil else { return }
        play("Basso")
        state.hud?.showError(message)
        setErrorState(message)
    }

    private func setErrorState(_ message: String) {
        state.voiceState = .error(message)
        errorReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            guard let self, case .error = self.state.voiceState else { return }
            self.state.voiceState = self.pendingTranscriptions > 0 ? .transcribing : .idle
        }
        errorReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: reset)
    }

    private func play(_ name: String) {
        guard settings.soundsEnabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}

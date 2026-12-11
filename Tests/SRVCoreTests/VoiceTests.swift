import XCTest
@testable import SRVCore

final class RecordingSessionTests: XCTestCase {
    func testReleaseFinishesAfterGraceAndKeepsLateFrames() {
        var s = RecordingSession(startedAt: 10)
        XCTAssertTrue(s.frameArrived(at: 10.1))
        XCTAssertNil(s.tick(at: 10.5))
        s.release(at: 11)
        XCTAssertFalse(s.isHeld)
        XCTAssertTrue(s.frameArrived(at: 11.3))       // inside the 0.35 s grace
        XCTAssertNil(s.tick(at: 11.3))
        XCTAssertNil(s.tick(at: 11.36))                // grace now runs from the last frame
        XCTAssertEqual(s.tick(at: 11.66), .finish(.released))
        XCTAssertFalse(s.frameArrived(at: 11.67))
        XCTAssertNil(s.tick(at: 12))
        XCTAssertEqual(s.frameCount, 2)
    }

    func testLateFrameAfterGraceIsRejectedEvenBeforeTick() {
        var s = RecordingSession(startedAt: 0)
        s.release(at: 1)
        XCTAssertFalse(s.frameArrived(at: 1.4))
    }

    func testPipelineBacklogAfterReleaseIsKept() {
        // Frames delayed by PacketLogger/helper keep trickling in well after the release.
        var s = RecordingSession(startedAt: 0)
        s.frameArrived(at: 0.5)
        s.release(at: 1)
        var t = 1.0
        while t < 2.0 {
            t += 0.3
            XCTAssertTrue(s.frameArrived(at: t), "late frame at \(t)")
            XCTAssertNil(s.tick(at: t + 0.01))
        }
        let last = t
        XCTAssertNil(s.tick(at: last + 0.34))
        XCTAssertEqual(s.tick(at: last + 0.36), .finish(.released))
        XCTAssertFalse(s.frameArrived(at: last + 0.37))
    }

    func testHardLimitBoundsTheTailAfterRelease() {
        var s = RecordingSession(startedAt: 0)
        s.release(at: 60)
        var t = 60.0
        var event: RecordingSession.Event?
        while event == nil && t < 70 { t += 0.1; s.frameArrived(at: t); event = s.tick(at: t) }
        XCTAssertEqual(event, .finish(.hardLimit))
        XCTAssertLessThanOrEqual(t, 65.2)
    }

    func testNoAudioReportedOnce() {
        var s = RecordingSession(startedAt: 0)
        XCTAssertNil(s.tick(at: 1.4))
        XCTAssertEqual(s.tick(at: 1.6), .noAudio)
        XCTAssertNil(s.tick(at: 1.7))
        XCTAssertNil(s.tick(at: 5))
        s.release(at: 6)
        XCTAssertEqual(s.tick(at: 6.4), .finish(.released))
    }

    func testStallAtRemoteCap() {
        var s = RecordingSession(startedAt: 0)
        var t = 0.0
        while t < 59.9 { s.frameArrived(at: t); XCTAssertNil(s.tick(at: t)); t += 0.02 }
        XCTAssertNil(s.tick(at: 60.5))
        XCTAssertEqual(s.tick(at: 61.0), .finish(.streamStopped(atLimit: true)))
        XCTAssertNil(s.tick(at: 62))
    }

    func testEarlyStallIsNotTheCap() {
        var s = RecordingSession(startedAt: 0)
        s.frameArrived(at: 0.2)
        s.frameArrived(at: 5)
        XCTAssertEqual(s.tick(at: 6.1), .finish(.streamStopped(atLimit: false)))
    }

    func testHardLimit() {
        var s = RecordingSession(startedAt: 0)
        var t = 0.0
        while t <= 65.5 { s.frameArrived(at: t); t += 0.5 }
        XCTAssertEqual(s.tick(at: 65.6), .finish(.hardLimit))
    }

    func testTooShortDiscard() {
        let s = RecordingSession(startedAt: 0)
        XCTAssertTrue(s.shouldDiscard(audioSeconds: 0.29))
        XCTAssertFalse(s.shouldDiscard(audioSeconds: 0.3))
    }

    func testWarningText() {
        let s = RecordingSession(startedAt: 100)
        XCTAssertNil(s.warningText(at: 149.9, warnAt: 50))
        XCTAssertEqual(s.warningText(at: 150, warnAt: 50), "还剩 10 秒")
        XCTAssertEqual(s.warningText(at: 150.5, warnAt: 50), "还剩 10 秒")
        XCTAssertEqual(s.warningText(at: 159.2, warnAt: 50), "还剩 1 秒")
        XCTAssertEqual(s.warningText(at: 163, warnAt: 50), "还剩 0 秒")
        XCTAssertNil(s.warningText(at: 163, warnAt: 0))
    }
}

final class VoiceAudioTests: XCTestCase {
    func testSequenceTracker() {
        var t = VoiceSequenceTracker()
        XCTAssertEqual(t.next(5), .decode(concealBefore: 0))
        XCTAssertEqual(t.next(6), .decode(concealBefore: 0))
        XCTAssertEqual(t.next(6), .duplicate)
        XCTAssertEqual(t.next(9), .decode(concealBefore: 2))
        XCTAssertEqual(t.next(20), .decode(concealBefore: 10))
        XCTAssertEqual(t.next(40), .decode(concealBefore: 0))  // jump > 10 missing: discontinuity
        XCTAssertEqual(t.next(0), .decode(concealBefore: 0))   // new hold restarts at zero
        var w = VoiceSequenceTracker()
        _ = w.next(0xFFFF)
        XCTAssertEqual(w.next(1), .decode(concealBefore: 1))   // wraps around
    }

    func testLevel() {
        XCTAssertEqual(AudioLevel.level(of: []), 0)
        XCTAssertEqual(AudioLevel.level(of: [Int16](repeating: 0, count: 320)), 0)
        XCTAssertEqual(AudioLevel.level(of: [Int16](repeating: 32767, count: 320)), 1, accuracy: 0.01)
        let quiet = AudioLevel.level(of: (0..<320).map { Int16(100 * sin(Double($0))) })
        let loud = AudioLevel.level(of: (0..<320).map { Int16(10_000 * sin(Double($0))) })
        XCTAssertLessThan(quiet, loud)
        XCTAssertGreaterThan(loud, 0.5)
    }

    func testReconnectBackoff() {
        var b = ReconnectBackoff()
        XCTAssertEqual((0..<6).map { _ in b.next() }, [2, 4, 8, 16, 30, 30])
        b.reset()
        XCTAssertEqual(b.next(), 2)
    }

    func testWav() {
        let wav = WavWriter.data([0, 1, -1, 32767], sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(Array(wav[24..<28]), [0x80, 0x3E, 0, 0])            // 16000 LE
        XCTAssertEqual(Array(wav.suffix(4)), [0xFF, 0xFF, 0xFF, 0x7F])
    }
}

final class TranscriptionRequestTests: XCTestCase {
    func testFieldsForGptTranscribe() {
        let f = TranscriptionRequest.fields(model: "gpt-transcribe", languages: [" ZH", "en", ""], prompt: "")
        XCTAssertEqual(f.map { "\($0.name)=\($0.value)" },
                       ["model=gpt-transcribe", "response_format=json", "languages[]=zh", "languages[]=en"])
    }

    func testFieldsForOtherModels() {
        let one = TranscriptionRequest.fields(model: "whisper-1", languages: ["zh"], prompt: "术语")
        XCTAssertEqual(one.map { "\($0.name)=\($0.value)" },
                       ["model=whisper-1", "response_format=json", "language=zh", "prompt=术语"])
        let two = TranscriptionRequest.fields(model: "gpt-4o-transcribe", languages: ["zh", "en"], prompt: "")
        XCTAssertEqual(two.map(\.name), ["model", "response_format"])
    }

    func testRequest() throws {
        var settings = VoiceSettings()
        settings.prompt = "Claude"
        let wav = WavWriter.data([1, 2], sampleRate: 16_000)
        let r = try TranscriptionRequest.make(settings: settings, apiKey: "test-key", wav: wav, boundary: "B")
        XCTAssertEqual(r.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.timeoutInterval, 30)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=B")
        let body = try XCTUnwrap(r.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ngpt-transcribe\r\n"))
        XCTAssertTrue(text.contains("name=\"languages[]\"\r\n\r\nzh\r\n"))
        XCTAssertTrue(text.contains("name=\"prompt\"\r\n\r\nClaude\r\n"))
        XCTAssertTrue(text.contains("filename=\"siri-remote.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF"))
        XCTAssertTrue(text.hasSuffix("\r\n--B--\r\n"))
        XCTAssertNotNil(body.range(of: wav))
    }

    func testRefusesNonHttps() {
        var settings = VoiceSettings()
        for endpoint in ["http://api.openai.com/v1/audio/transcriptions", "ftp://x", "not a url", "https://"] {
            settings.endpoint = endpoint
            XCTAssertThrowsError(try TranscriptionRequest.make(settings: settings, apiKey: "k", wav: Data())) {
                XCTAssertEqual($0 as? TranscriptionRequest.Failure, .insecureEndpoint)
            }
        }
    }

    func testParse() {
        XCTAssertEqual(TranscriptionRequest.parse(status: 200, body: Data(#"{"text":" 你好 \n"}"#.utf8)), .success("你好"))
        XCTAssertEqual(TranscriptionRequest.parse(status: 200, body: Data("nope".utf8)), .failure(.badResponse))
        XCTAssertEqual(TranscriptionRequest.parse(status: 401, body: Data(#"{"error":{"message":"bad key"}}"#.utf8)),
                       .failure(.http(status: 401, message: "bad key")))
        XCTAssertEqual(TranscriptionRequest.parse(status: 500, body: Data("oops".utf8)),
                       .failure(.http(status: 500, message: "oops")))
    }
}

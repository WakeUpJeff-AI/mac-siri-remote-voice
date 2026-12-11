import XCTest
@testable import SRVCore

final class GestureEngineTests: XCTestCase {
    private func engine(_ configs: [RemoteControl: GestureConfig]) -> GestureEngine {
        GestureEngine { configs[$0] ?? GestureConfig() }
    }

    func testPlainButtonFiresOnDownInstantly() {
        let e = engine([:])
        XCTAssertEqual(e.down(.select, at: 0), [.press(.select, .single)])
        XCTAssertEqual(e.up(.select, at: 0.1), [])
    }

    func testRepeatWhileHeld() {
        let e = engine([.ringUp: GestureConfig(repeats: true)])
        XCTAssertEqual(e.down(.ringUp, at: 0), [.press(.ringUp, .single)])
        XCTAssertEqual(e.tick(at: 0.3), [])
        XCTAssertEqual(e.tick(at: 0.41), [.repeatPress(.ringUp)])
        XCTAssertEqual(e.tick(at: 0.45), [])
        XCTAssertEqual(e.tick(at: 0.49), [.repeatPress(.ringUp)])
        XCTAssertEqual(e.up(.ringUp, at: 0.5), [])
        XCTAssertEqual(e.tick(at: 1.0), [])
    }

    func testLongPress() {
        let e = engine([.back: GestureConfig(hasLong: true)])
        XCTAssertEqual(e.down(.back, at: 0), [])
        XCTAssertEqual(e.tick(at: 0.4), [])
        XCTAssertEqual(e.tick(at: 0.51), [.press(.back, .long)])
        XCTAssertEqual(e.tick(at: 0.8), [])
        XCTAssertEqual(e.up(.back, at: 0.9), [])
    }

    func testShortPressWithLongBoundGivesSingleOnRelease() {
        let e = engine([.back: GestureConfig(hasLong: true)])
        XCTAssertEqual(e.down(.back, at: 0), [])
        XCTAssertEqual(e.up(.back, at: 0.2), [.press(.back, .single)])
    }

    func testDoublePress() {
        let e = engine([.back: GestureConfig(hasDouble: true)])
        XCTAssertEqual(e.down(.back, at: 0), [])
        XCTAssertEqual(e.up(.back, at: 0.1), [])
        XCTAssertEqual(e.down(.back, at: 0.25), [.press(.back, .double)])
        XCTAssertEqual(e.up(.back, at: 0.3), [])
        XCTAssertEqual(e.tick(at: 1), [])
    }

    func testSingleAfterDoubleWindowExpires() {
        let e = engine([.back: GestureConfig(hasDouble: true)])
        _ = e.down(.back, at: 0)
        _ = e.up(.back, at: 0.1)
        XCTAssertEqual(e.tick(at: 0.3), [])
        XCTAssertEqual(e.tick(at: 0.41), [.press(.back, .single)])
        XCTAssertFalse(e.needsTicks)
    }

    func testHoldToTalk() {
        let e = engine([.siri: GestureConfig(hasDouble: true, isHold: true)])
        XCTAssertEqual(e.down(.siri, at: 0), [.holdBegan(.siri)])
        XCTAssertEqual(e.tick(at: 5), [])
        XCTAssertEqual(e.up(.siri, at: 9), [.holdEnded(.siri)])
    }

    func testHoldButtonDoubleTap() {
        let e = engine([.siri: GestureConfig(hasDouble: true, isHold: true)])
        XCTAssertEqual(e.down(.siri, at: 0), [.holdBegan(.siri)])
        XCTAssertEqual(e.up(.siri, at: 0.1), [.holdEnded(.siri)])
        XCTAssertEqual(e.down(.siri, at: 0.25), [.press(.siri, .double)])
        XCTAssertEqual(e.up(.siri, at: 0.3), [])
        // A long hold right after a double is a normal hold again.
        XCTAssertEqual(e.down(.siri, at: 2), [.holdBegan(.siri)])
    }

    func testResetEndsActiveHold() {
        let e = engine([.siri: GestureConfig(isHold: true)])
        _ = e.down(.siri, at: 0)
        XCTAssertEqual(e.reset(), [.holdEnded(.siri)])
        XCTAssertEqual(e.up(.siri, at: 1), [])
    }
}

final class ModelTests: XCTestCase {
    func testTriggerKeysRoundTrip() {
        for t in Trigger.all { XCTAssertEqual(Trigger(key: t.key), t) }
        XCTAssertNil(Trigger(key: "button.nope.single"))
        XCTAssertNil(Trigger(key: "rm -rf"))
    }

    func testSettingsRoundTrip() throws {
        var s = AppSettings()
        s.voice.model = "whisper-1"
        s.modes[.chrome]?.bindings[.button(.back, .long)] = .typeText("你好")
        s.naturalScroll = false
        s.dragScrollSpeed = 1.7
        let back = AppSettings.decode(s.encoded())
        XCTAssertEqual(back, s)
    }

    func testBrokenSettingsFallBackToDefaults() {
        XCTAssertEqual(AppSettings.decode(Data("not json".utf8)), AppSettings())
        let partial = #"{"soundsEnabled": false, "modes": [{"id":"general","bindings":{"button.back.single":{"bogus":1},"gesture.swipeUp":{"none":{}}}}]}"#
        let s = AppSettings.decode(Data(partial.utf8))
        XCTAssertFalse(s.soundsEnabled)
        XCTAssertEqual(s.mode(.general).bindings[.gesture(.swipeUp)], Action.none)
        XCTAssertNil(s.mode(.general).bindings[.button(.back, .single)])   // invalid entry dropped
        XCTAssertEqual(s.mode(.claude), DefaultBindings.modes[.claude])
    }

    func testHttpsOnlyEndpoint() {
        var v = VoiceSettings()
        XCTAssertNotNil(v.validatedEndpoint)
        v.endpoint = "http://api.openai.com/v1/audio/transcriptions"
        XCTAssertNil(v.validatedEndpoint)
        v.endpoint = "file:///etc/passwd"
        XCTAssertNil(v.validatedEndpoint)
    }

    func testHIDMapping() {
        XCTAssertEqual(RemoteControl.fromHID(usagePage: 0x0C, usage: 0x04), .siri)
        XCTAssertEqual(RemoteControl.fromHID(usagePage: 0x0C, usage: 0xE2), .mute)
        XCTAssertEqual(RemoteControl.fromHID(usagePage: 0x0C, usage: 0x224), .back)
        XCTAssertNil(RemoteControl.fromHID(usagePage: 0x07, usage: 0x04))
    }

    func testEveryPresetHasAReadableTitleAndSpinPresetsAreSpinActions() {
        for p in Catalog.presets { XCTAssertFalse(Catalog.title(for: p.action).isEmpty) }
        for p in Catalog.spinPresets { XCTAssertTrue(p.action.isSpinAction, p.id) }
        XCTAssertTrue(DefaultBindings.general[.gesture(.ringSpin)]!.isSpinAction)
    }
}

final class ResolverTests: XCTestCase {
    func testInheritanceAndOverlay() {
        let s = AppSettings()
        var r = BindingResolver(settings: s, mode: .chrome, mouseOverlay: false)
        XCTAssertEqual(r.action(for: .button(.ringLeft, .single)),
                       .keystroke(KeyCombo(KeyCodes.leftBracket, command: true)))       // chrome override
        XCTAssertEqual(r.action(for: .button(.siri, .single)), .app(.voiceHold))        // inherited
        r.mouseOverlay = true
        XCTAssertEqual(r.action(for: .button(.select, .single)), .mouse(.leftClick))
        XCTAssertNil(r.action(for: .gesture(.swipeUp)))                                 // .none blocks
        XCTAssertNil(r.action(for: .gesture(.ringSpin)))                               // v2: drag scrolls
    }

    func testGestureConfig() {
        let r = BindingResolver(settings: AppSettings(), mode: .general, mouseOverlay: false)
        XCTAssertEqual(r.gestureConfig(for: .siri), GestureConfig(hasDouble: true, isHold: true))
        XCTAssertEqual(r.gestureConfig(for: .ringUp), GestureConfig(repeats: true))
        XCTAssertEqual(r.gestureConfig(for: .back), GestureConfig(hasLong: true))
    }

    func testAutoMode() {
        let s = AppSettings()
        XCTAssertEqual(s.autoMode(forBundleID: "com.google.Chrome"), .chrome)
        XCTAssertEqual(s.autoMode(forBundleID: "com.apple.Terminal"), .claude)
        XCTAssertEqual(s.autoMode(forBundleID: "com.apple.mail"), .general)
        XCTAssertEqual(s.autoMode(forBundleID: nil), .general)
    }
}

final class ProtocolTests: XCTestCase {
    func testRoundTripAndFragmentation() {
        let messages: [HelperProtocol.Message] = [
            .hello(version: 1),
            .voiceFrame(sequence: 0xBEEF, attributeHandle: 0x36, opus: Data([0xB8, 1, 2, 3])),
            .status(state: "capturing", detail: "中文"),
        ]
        let bytes = messages.reduce(Data()) { $0 + HelperProtocol.encode($1) }
        let d = HelperProtocol.Decoder()
        var out: [HelperProtocol.Message] = []
        for b in bytes { out += d.feed(Data([b])) }            // one byte at a time
        XCTAssertEqual(out, messages)
    }

    func testGarbageIsSkipped() {
        let d = HelperProtocol.Decoder()
        var junk = Data([0x7F, 2, 0, 9, 9])                      // unknown type
        junk += Data([0x01, 2, 0, 1, 2])                         // voice frame too short
        junk += HelperProtocol.encode(.hello(version: 1))
        XCTAssertEqual(d.feed(junk), [.hello(version: 1)])
    }
}

final class CircularScrollTests: XCTestCase {
    func testClockwiseRotationProducesScroll() {
        let d = CircularScrollDetector(config: .default)
        var total = 0.0
        for i in 0..<40 {
            let a = Double(i) * 0.08
            total += d.feed(x: 0.5 + 0.45 * cos(a), y: 0.5 + 0.45 * sin(a))
        }
        XCTAssertGreaterThan(total, 2.0)
        d.reset()
        XCTAssertEqual(d.feed(x: 0.5, y: 0.5), 0)                // centre dead zone
    }
}

final class VoiceParserTests: XCTestCase {
    func testTruncatedAndRandomInputNeverCrashes() {
        var rng = SystemRandomNumberGenerator()
        let x = PklgVoiceExtractor()
        for _ in 0..<200 {
            let n = Int.random(in: 0...300, using: &rng)
            let bytes = (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
            _ = x.ingest(Data(bytes))
        }
        XCTAssertNil(VoiceFrameParser.parse(bytes: [0x04, 0x00, 0x1B], handle: "0x0001"))
    }
}

final class HardeningTests: XCTestCase {
    private func pdu(opus: [UInt8], cid: [UInt8] = [0x04, 0x00], lengthDelta: Int = 0) -> [UInt8] {
        let value: [UInt8] = [0xCA, 0x5B, 0x01, 0x00, UInt8(opus.count)] + opus
        let att: [UInt8] = [0x1B, 0x36, 0x00] + value
        let len = att.count + lengthDelta
        return [UInt8(len & 0xFF), UInt8(len >> 8)] + cid + att
    }

    func testStrictPDUParsing() {
        let good = pdu(opus: [0xB8, 1, 2, 3])
        XCTAssertNotNil(VoiceFrameParser.parse(pdu: good, handle: "0x0406"))
        XCTAssertNil(VoiceFrameParser.parse(pdu: pdu(opus: [0xB8, 1, 2, 3], cid: [0x05, 0x00]), handle: "x"))
        XCTAssertNil(VoiceFrameParser.parse(pdu: pdu(opus: [0xB8, 1, 2, 3], lengthDelta: 1), handle: "x"))   // claims more than present
        XCTAssertNotNil(VoiceFrameParser.parse(pdu: good + [0xEE, 0xEE], handle: "x"))                        // trailing bytes ignored
        XCTAssertNil(VoiceFrameParser.parse(pdu: pdu(opus: [0xB8, 1, 2, 3], lengthDelta: -3), handle: "x"))  // opus cut off by declared length
        // "04 00 1B" buried inside another channel's payload is not voice.
        let buried: [UInt8] = [0x10, 0x00, 0x40, 0x00, 0x99] + good.suffix(from: 2)
        XCTAssertNil(VoiceFrameParser.parse(pdu: buried, handle: "x"))
    }

    func testCorruptRecordLengthResyncs() {
        let x = PklgVoiceExtractor()
        _ = x.ingest(Data([0x00, 0x00, 0x00, 0x02, 9, 9, 9]))            // length 2 < 9
        _ = x.ingest(Data([0x7F, 0xFF, 0xFF, 0xFF]))                       // absurd length
        // A valid record afterwards still parses.
        var rec = [UInt8]()
        let payload = pdu(opus: [0xB8, 7, 7])
        let acl: [UInt8] = [0x06, 0x24, UInt8(payload.count), 0x00] + payload
        let len = UInt32(9 + acl.count)
        rec += [UInt8(len >> 24), UInt8(len >> 16 & 0xFF), UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF)]
        rec += [0, 0, 0, 0, 0, 0, 0, 0, 0x03] + acl
        XCTAssertEqual(x.ingest(Data(rec)).count, 1)
        XCTAssertEqual(x.corruptions, 2)
    }

    func testEndpointHostIsPinned() {
        var v = VoiceSettings()
        v.endpoint = "https://evil.example.com/v1/audio/transcriptions"
        XCTAssertNil(v.validatedEndpoint)
        v.endpoint = "https://user:pw@api.openai.com/v1/audio/transcriptions"
        XCTAssertNil(v.validatedEndpoint)
        v.endpoint = "https://API.OPENAI.COM/v1/audio/transcriptions"
        XCTAssertNotNil(v.validatedEndpoint)
    }
}

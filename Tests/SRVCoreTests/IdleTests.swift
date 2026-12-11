import XCTest
@testable import SRVCore

/// The pieces that keep the helper asleep while nothing happens (FileChangeWaiter / FileFollower),
/// plus the defaults added for the public version.
final class FileFollowerTests: XCTestCase {
    private var path = ""
    private var readFD: Int32 = -1
    private var writeFD: Int32 = -1

    override func setUp() {
        path = NSTemporaryDirectory() + "srv-follow-\(UUID().uuidString).bin"
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: nil))
        readFD = open(path, O_RDONLY)
        writeFD = open(path, O_WRONLY | O_APPEND)
        XCTAssertGreaterThanOrEqual(readFD, 0)
        XCTAssertGreaterThanOrEqual(writeFD, 0)
    }

    override func tearDown() {
        close(readFD)
        close(writeFD)
        unlink(path)
    }

    private func append(_ bytes: [UInt8]) {
        let n = bytes.withUnsafeBytes { write(writeFD, $0.baseAddress, $0.count) }
        XCTAssertEqual(n, bytes.count)
    }

    func testWaiterTimesOutWhenNothingHappens() throws {
        let waiter = try XCTUnwrap(FileChangeWaiter(fileDescriptor: readFD))
        let start = Date()
        XCTAssertEqual(waiter.wait(timeout: 0.15), .timedOut)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.1)
    }

    func testWaiterWakesOnAppend() throws {
        let waiter = try XCTUnwrap(FileChangeWaiter(fileDescriptor: readFD))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { self.append([1, 2, 3]) }
        let start = Date()
        XCTAssertEqual(waiter.wait(timeout: 5), .changed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testWaiterRemembersAWriteMadeBeforeWaiting() throws {
        let waiter = try XCTUnwrap(FileChangeWaiter(fileDescriptor: readFD))
        append([9])                                   // lands between "read returned 0" and wait()
        XCTAssertEqual(waiter.wait(timeout: 0), .changed)
        XCTAssertEqual(waiter.wait(timeout: 0.05), .timedOut)     // reported once
    }

    func testInvalidDescriptorIsRefusedAndFollowerReturns() {
        XCTAssertNil(FileChangeWaiter(fileDescriptor: -1))
        var calls = 0
        FileFollower.follow(fileDescriptor: -1, isCurrent: { true }, onData: { _ in calls += 1; return .wanted })
        XCTAssertEqual(calls, 0)                       // read fails: returns instead of spinning
    }

    func testWaiterReportsDeletion() throws {
        let waiter = try XCTUnwrap(FileChangeWaiter(fileDescriptor: readFD))
        unlink(path)
        XCTAssertEqual(waiter.wait(timeout: 1), .gone)
    }

    /// Everything the writer appends arrives, in order, and the follower returns once it is
    /// told to stop — the way the helper stops a capture (delete the file, bump the generation).
    func testFollowerDeliversEverythingAndStops() {
        let lock = NSLock()
        var received = [UInt8]()
        var current = true
        let finished = expectation(description: "follower returned")
        let fd = readFD
        Thread.detachNewThread {
            FileFollower.follow(fileDescriptor: fd, isCurrent: {
                lock.lock(); defer { lock.unlock() }
                return current
            }, onData: { data in
                lock.lock(); defer { lock.unlock() }
                received.append(contentsOf: data)
                return .wanted
            })
            finished.fulfill()
        }

        var expected = [UInt8]()
        for i in 0..<200 {
            let chunk = [UInt8](repeating: UInt8(i % 251), count: 97)
            expected.append(contentsOf: chunk)
            append(chunk)
            if i % 4 == 0 { usleep(2_000) }
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock(); let done = received.count == expected.count; lock.unlock()
            if done { break }
            usleep(5_000)
        }
        lock.lock()
        XCTAssertEqual(received, expected)
        current = false
        lock.unlock()
        unlink(path)                                  // wakes the follower (.gone)
        wait(for: [finished], timeout: 3)
    }

    /// Unrelated traffic is read in batches: far fewer wake-ups than writes, nothing lost.
    func testFollowerCoalescesUnrelatedTraffic() {
        let lock = NSLock()
        var bytes = 0
        var calls = 0
        var current = true
        let finished = expectation(description: "follower returned")
        let fd = readFD
        Thread.detachNewThread {
            FileFollower.follow(fileDescriptor: fd, idleCoalesce: 0.05, isCurrent: {
                lock.lock(); defer { lock.unlock() }
                return current
            }, onData: { data in
                lock.lock(); defer { lock.unlock() }
                bytes += data.count
                calls += 1
                return .unrelated
            })
            finished.fulfill()
        }
        usleep(50_000)                                // let the follower reach its first wait
        let writes = 100
        for _ in 0..<writes {                         // ~0.5 s of "mouse traffic"
            append([UInt8](repeating: 7, count: 20))
            usleep(5_000)
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock(); let done = bytes == writes * 20; lock.unlock()
            if done { break }
            usleep(5_000)
        }
        lock.lock()
        XCTAssertEqual(bytes, writes * 20)
        XCTAssertLessThan(calls, writes / 2, "expected batched reads, got \(calls) for \(writes) writes")
        current = false
        lock.unlock()
        unlink(path)
        wait(for: [finished], timeout: 3)
    }
}

final class PublicDefaultsTests: XCTestCase {
    /// Off by default: pausing capture can clip the first words after the remote wakes up, so
    /// it is the user's choice.
    func testPauseCaptureWhenRemoteAwayDefaultsOffAndRoundTrips() {
        XCTAssertFalse(AppSettings().pauseCaptureWhenRemoteAway)
        var s = AppSettings()
        s.pauseCaptureWhenRemoteAway = true
        XCTAssertTrue(AppSettings.decode(s.encoded()).pauseCaptureWhenRemoteAway)
        // A settings file written before the flag existed gets the default.
        XCTAssertFalse(AppSettings.decode(Data(#"{"version":4}"#.utf8)).pauseCaptureWhenRemoteAway)
    }

    func testBrowserModeCoversCommonBrowsers() {
        let s = AppSettings()
        for id in ["com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac"] {
            XCTAssertEqual(s.autoMode(forBundleID: id), .chrome, id)
        }
    }

    func testBuiltInWheelAppsShipWithEveryMac() {
        XCTAssertFalse(DefaultBindings.wheelApps.isEmpty)
        XCTAssertTrue(DefaultBindings.wheelApps.allSatisfy { $0.bundleID.hasPrefix("com.apple.") })
        // The suggestions end with the built-in list, so filtering by "installed" is never empty.
        XCTAssertEqual(Array(DefaultBindings.wheelCandidates.suffix(DefaultBindings.wheelApps.count)),
                       DefaultBindings.wheelApps)
    }

    func testNoTranscriptionPromptOrExtraHostByDefault() {
        let v = VoiceSettings()
        XCTAssertEqual(v.prompt, "")
        XCTAssertEqual(VoiceSettings.allowedHosts, ["api.openai.com"])
        XCTAssertEqual(v.validatedEndpoint?.host, "api.openai.com")
    }
}

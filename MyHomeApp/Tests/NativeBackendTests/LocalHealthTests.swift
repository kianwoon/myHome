import XCTest
@testable import NativeBackend

final class LocalHealthTests: XCTestCase {
    private func health(_ clock: TestClock, enabled: Bool = true, codes: [String] = ["914"]) -> LocalHealth {
        LocalHealth(config: LocalHealthConfig(enabled: enabled, codes: codes, backoffSeconds: 300, maxBackoffSeconds: 3600),
                    clock: clock.reader)
    }

    func testTriggerCodeSkipsLocalForTheBackoffWindow() {
        let clock = TestClock()
        let health = health(clock)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"))
        health.noteFailure(id: "a", code: 914)
        XCTAssertTrue(health.shouldSkipLocal(id: "a"))
        XCTAssertFalse(health.shouldSkipLocal(id: "b"), "per device")
        clock.advance(299)
        XCTAssertTrue(health.shouldSkipLocal(id: "a"))
        clock.advance(2)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"), "one local attempt is allowed once the window ends")
    }

    func testRepeatFailuresDoubleTheWindowUpToTheCap() {
        let clock = TestClock()
        let health = health(clock)
        var windows: [TimeInterval] = []
        for _ in 0..<6 {
            health.noteFailure(id: "a", code: 914)
            windows.append(health.window(afterFailures: windows.count + 1))
            clock.advance(10_000)
        }
        XCTAssertEqual(windows, [300, 600, 1200, 2400, 3600, 3600])
        health.noteFailure(id: "a", code: 914)
        clock.advance(3599)
        XCTAssertTrue(health.shouldSkipLocal(id: "a"))
        clock.advance(2)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"))
    }

    func testOtherCodesAndNilNeverArmTheSkip() {
        let clock = TestClock()
        let health = health(clock)
        for code in [901, 905, 902, 904, 900] { health.noteFailure(id: "a", code: code) }
        health.noteFailure(id: "a", code: nil)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"))
    }

    func testTriggerListComesFromConfig() {
        let clock = TestClock()
        let health = health(clock, codes: ["914", "905"])
        health.noteFailure(id: "a", code: 905)
        XCTAssertTrue(health.shouldSkipLocal(id: "a"))
    }

    func testSuccessClearsTheDeviceAndTheCount() {
        let clock = TestClock()
        let health = health(clock)
        health.noteFailure(id: "a", code: 914)
        health.noteFailure(id: "a", code: 914)
        health.noteSuccess(id: "a")
        XCTAssertFalse(health.shouldSkipLocal(id: "a"))
        health.noteFailure(id: "a", code: 914)
        clock.advance(301)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"), "the count restarted at one: a 300 s window")
    }

    func testDisabledNeverSkips() {
        let clock = TestClock()
        let health = health(clock, enabled: false)
        health.noteFailure(id: "a", code: 914)
        XCTAssertFalse(health.shouldSkipLocal(id: "a"))
    }
}

final class NativeBackendConfigTests: XCTestCase {
    func testRoundTripsThroughJSON() throws {
        let config = Fixture.config()
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(NativeBackendConfig.self, from: data), config)
    }

    func testAMissingFieldIsADecodeFailureNotADefault() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Fixture.config())) as? [String: Any])
        var health = try XCTUnwrap(object["health"] as? [String: Any])
        health.removeValue(forKey: "backoffSeconds")
        object["health"] = health
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(NativeBackendConfig.self, from: data))
    }
}

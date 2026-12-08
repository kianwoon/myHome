// The backend factory: native only, a loud unavailable bridge on a bad config; the native adapter's seam behaviour.
import NativeBackend
import TuyaLocal
import XCTest
@testable import MyHomeCore

final class HomeBridgeFactoryTests: XCTestCase {
    private var plistURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Xcode/Info.plist")
    }

    private func envFile(_ test: XCTestCase, _ section: [String: Any]) throws -> [String: String] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-backend-" + UUID().uuidString + ".plist")
        try PropertyListSerialization.data(fromPropertyList: section, format: .xml, options: 0).write(to: url)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return [HomeBridgeFactory.environmentFileKey: url.path]
    }

    private func shippedSection() throws -> [String: Any] {
        let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), options: [], format: nil)
        return try XCTUnwrap((root as? [String: Any])?[HomeBridgeFactory.infoDictionaryKey] as? [String: Any])
    }

    func testNoConfigGivesTheUnavailableBridge() async throws {
        let bundle = Bundle(for: HomeBridgeFactoryTests.self)
        XCTAssertNil(HomeBridgeFactory.nativeConfig(bundle: bundle, environment: [:]))
        let bridge = HomeBridgeFactory.make(bundle: bundle, environment: [:])
        XCTAssertTrue(bridge is UnavailableBridge)
        let reply = try await bridge.request(["cmd": "ping"], timeout: 1)
        XCTAssertEqual(reply["ok"] as? Bool, false)
        XCTAssertEqual(reply["error"] as? String, HomeBridgeFactory.missingSectionText)
    }

    func testShippedPlistSelectsTheNativeBackend() throws {
        let env = try envFile(self, try shippedSection())
        let bundle = Bundle(for: HomeBridgeFactoryTests.self)
        XCTAssertEqual(HomeBridgeFactory.nativeConfig(bundle: bundle, environment: env)?.texts.missingKeys, [])
        XCTAssertTrue(HomeBridgeFactory.make(bundle: bundle, environment: env) is NativeBridgeAdapter)
    }

    func testBrokenConfigAnswersEveryRequestWithTheConfiguredText() async throws {
        let text = "configured failure text"
        let env = try envFile(self, [HomeBridgeFactory.unavailableTextKey: text,
                                     HomeBridgeFactory.configKey: ["backend": [String: Any]()]])
        let bundle = Bundle(for: HomeBridgeFactoryTests.self)
        XCTAssertNil(HomeBridgeFactory.nativeConfig(bundle: bundle, environment: env))
        let bridge = HomeBridgeFactory.make(bundle: bundle, environment: env)
        XCTAssertTrue(bridge is UnavailableBridge)
        for command in ["ping", "status", "set"] {
            let reply = try await bridge.request(["cmd": command], timeout: 1)
            XCTAssertEqual(reply["ok"] as? Bool, false)
            XCTAssertEqual(reply["error"] as? String, text)
        }
    }

    func testResumeOnceTakesTheFirstResult() async throws {
        struct Late: Error {}
        let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
            let once = ResumeOnce(continuation)
            once.resume(.success(["ok": true]))
            once.resume(.failure(Late()))
        }
        XCTAssertEqual(reply["ok"] as? Bool, true)
    }

    private struct SlowScanner: TuyaScanning {
        func scan(config: TuyaDiscoveryConfig) async -> [TuyaDiscoveredDevice] {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            return []
        }
    }

    private func adapter(slowScan: Bool = false) throws -> HomeBridge {
        let raw = try XCTUnwrap(shippedSection()[HomeBridgeFactory.configKey] as? [String: Any])
        let config = try NativeBridgeConfig.decode(plist: PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("adapter-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        var deps = NativeBridgeDependencies.live(config, environment: [config.backend.dataDirectory.overrideVariable: directory.path])
        if slowScan { deps.scanner = SlowScanner() }
        return NativeBridgeAdapter(backend: NativeBridge(config: config, dependencies: deps))
    }

    func testAdapterTimesOutASlowBackendForThatRequestOnly() async throws {
        let bridge = try adapter(slowScan: true)
        do {
            _ = try await bridge.request(["cmd": "rescan", "window": 15], timeout: 0.1)
            XCTFail("expected a timeout")
        } catch BridgeError.timeout {
            // expected
        }
        let ping = try await bridge.request(["cmd": "ping"], timeout: 5)
        XCTAssertEqual(ping["ok"] as? Bool, true)
    }

    func testAdapterAnswersThroughTheSeam() async throws {
        let bridge = try adapter()
        let reply = try await bridge.request(["cmd": "ping"], timeout: 5)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        let unknown = try await bridge.request(["cmd": "nope"], timeout: 5)
        XCTAssertEqual(unknown["error"] as? String, "unknown command")
        bridge.stop()
    }
}

import Foundation
import HomeReach
import XCTest
@testable import BriturnCloud
@testable import MyHomeCore

/// Answers each state request by the lights it asks for, whatever order the requests arrive in.
private actor LightCloud: BriturnHTTPTransport {
    private var failing: Set<Int>
    private let failure: Int
    /// The failing lights are refused only this many times.
    private var failuresLeft: Int
    private let slow: Set<Int>
    /// State reads fail only once a command was sent.
    private let failsAfterCommand: Bool
    /// What every light reads: on or off.
    private let state: String
    private(set) var clockSyncs = 0
    private(set) var asked: [[Int]] = []
    private(set) var commanded: [Int] = []
    private(set) var slowAnswered = false
    private var active = 0
    private(set) var mostAtOnce = 0

    init(failing: Set<Int> = [], failure: Int = 500, times: Int = .max, slow: Set<Int> = [], failsAfterCommand: Bool = false,
         on: Bool = false) {
        self.failing = failing
        self.failure = failure
        failuresLeft = times
        self.slow = slow
        self.failsAfterCommand = failsAfterCommand
        state = on ? "815f23611050000000380a000f15" : "815f24611050000000380a000f16"
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        func reply(_ status: Int, _ body: [String: Any]) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: body),
             HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        active += 1
        mostAtOnce = max(mostAtOnce, active)
        defer { active -= 1 }
        guard request.url!.path == "/app/command/custom" else {
            clockSyncs += 1
            try await Task.sleep(for: .milliseconds(20))
            return try reply(200, ["code": 0, "data": ["time": 1_700_000_000]])
        }
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let ids = (body["body"] as! [[String: Any]]).map { $0["id"] as! Int }
        if body["type"] as? String == "device.hex" {
            commanded += ids
            return try reply(200, ["code": 0, "data": []])
        }
        asked.append(ids)
        let isSlow = !slow.isDisjoint(with: ids)
        try await Task.sleep(for: .milliseconds(isSlow ? 300 : 20))
        if isSlow { slowAnswered = true }
        if !failing.isDisjoint(with: ids), failuresLeft > 0, !failsAfterCommand || !commanded.isEmpty {
            failuresLeft -= 1
            return try reply(failure, [:])
        }
        return try reply(200, ["code": 0, "data": ids.map { ["id": $0, "state": state] }])
    }
}

private actor Batches {
    private(set) var ids: [[Int]] = []
    private(set) var beforeTheSlowLight: [Int] = []
    func add(_ devices: [BriturnCloudDevice], slowAnswered: Bool = false) {
        ids.append(devices.map(\.deviceID))
        if !slowAnswered { beforeTheSlowLight += devices.map(\.deviceID) }
    }
}

private final class NoBridge: BridgeSending, @unchecked Sendable {
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] { ["ok": true] }
}

/// Light states are read in small requests sent together, each answer used as it arrives.
final class BriturnStateReadTests: XCTestCase {
    private func storage() -> MemorySessions {
        let storage = MemorySessions()
        storage.session = BriturnCloudSession(
            account: BriturnCloudAccount(maskedEmail: "t…@example.invalid", region: .us, signedInAt: Date()),
            token: "TEST_OLD", apiURL: URL(string: "https://app-us.briturn.net")!)
        return storage
    }

    private func client(_ cloud: LightCloud, _ storage: MemorySessions, parallel: Int = 3) -> BriturnCloudClient {
        let base = BriturnCloudConfig.fixture
        return BriturnCloudClient(transport: cloud, storage: storage, config: BriturnCloudConfig(
            hostTemplate: base.hostTemplate, keychainService: base.keychainService, appKey: base.appKey,
            appSecure: base.appSecure, appVersion: base.appVersion, appBuild: base.appBuild, osName: base.osName,
            osVersion: base.osVersion, platform: base.platform, sdkVersion: base.sdkVersion, apiVersion: base.apiVersion,
            stateRead: .init(lightsPerRequest: 2, parallelRequests: parallel)))
    }

    private func lights(_ count: Int) throws -> [BriturnCloudDevice] {
        try (1...count).map { number in
            try BriturnCloudDevice(json: ["deviceId": number, "entityType": "TCP_WF", "productId": 95,
                                          "macAddress": String(format: "AABBCCDDEE%02d", number), "name": "L\(number)",
                                          "functionList": [["function": "POWER"], ["function": "RGB"]]], homeID: 1)
        }
    }

    func testEveryLightIsReadInBoundedRequestsWithOneClockSync() async throws {
        let cloud = LightCloud()
        let states = try await client(cloud, storage()).queryStates(devices: try lights(9))
        XCTAssertEqual(states.count, 9)
        let asked = await cloud.asked
        XCTAssertEqual(asked.map(\.count).sorted(), [1, 2, 2, 2, 2])
        let most = await cloud.mostAtOnce, syncs = await cloud.clockSyncs
        XCTAssertEqual(most, 3)
        XCTAssertEqual(syncs, 1)
    }

    func testTheOthersAreDeliveredWhileASlowLightIsStillAway() async throws {
        let batches = Batches(), cloud = LightCloud(slow: [1])
        _ = try await client(cloud, storage()).queryStates(devices: try lights(6)) { asked, _ in
            await batches.add(asked, slowAnswered: await cloud.slowAnswered)
        }
        let early = await batches.beforeTheSlowLight
        XCTAssertEqual(early.sorted(), [3, 4, 5, 6])
    }

    func testAFailedRequestStillDeliversTheOthersAndIsThrown() async throws {
        let batches = Batches()
        do {
            _ = try await client(LightCloud(failing: [1]), storage()).queryStates(devices: try lights(6)) { asked, _ in
                await batches.add(asked)
            }
            XCTFail("a failed request must be reported")
        } catch {}
        let ids = await batches.ids
        XCTAssertEqual(ids.flatMap { $0 }.sorted(), [3, 4, 5, 6], "the failed lights are not reported as silent")
    }

    func testAFailedReadBackKeepsWhatTheOtherLightsConfirmed() async throws {
        let cloud = LightCloud(failing: [1], failsAfterCommand: true)
        let all = try lights(6)
        let confirmed = try await client(cloud, storage()).control(devices: all, on: false)
        XCTAssertEqual(Set(confirmed.keys), Set(all.dropFirst(2).map(\.canonicalID)))
        let commanded = await cloud.commanded
        XCTAssertEqual(commanded.sorted(), [1, 2, 3, 4, 5, 6])
    }

    func testAReadBackThatFailsForEveryLightIsUnconfirmedNotFailed() async throws {
        let cloud = LightCloud(failing: [1], failsAfterCommand: true)
        do {
            _ = try await client(cloud, storage()).control(devices: try lights(2), on: false)
            XCTFail("nothing confirmed the command")
        } catch BriturnCloudError.commandUnconfirmed {}
    }

    func testAFailedReadBeforeACommandLeavesOutOnlyItsOwnLights() async throws {
        let cloud = LightCloud(failing: [1])
        _ = try await client(cloud, storage()).control(devices: try lights(6), on: false)
        let commanded = await cloud.commanded
        XCTAssertEqual(commanded.sorted(), [3, 4, 5, 6])
    }

    func testARejectedSessionIsCheckedOnceMoreThenDeleted() async throws {
        let storage = storage(), cloud = LightCloud(failing: [1], failure: 401)
        do {
            _ = try await client(cloud, storage, parallel: 1).queryStates(devices: try lights(6))
            XCTFail("expected unauthorized")
        } catch BriturnCloudError.unauthorized {}
        XCTAssertNil(storage.session)
        let asked = await cloud.asked
        XCTAssertEqual(asked, [[1, 2], [1, 2]], "nothing else is sent once refused")
    }

    func testOneRefusalAmongRequestsSentTogetherKeepsTheSession() async throws {
        let storage = storage(), batches = Batches()
        do {
            _ = try await client(LightCloud(failing: [1], failure: 401, times: 1), storage).queryStates(devices: try lights(6)) { asked, _ in
                await batches.add(asked)
            }
        } catch BriturnCloudError.network {}
        XCTAssertNotNil(storage.session)
        let ids = await batches.ids
        XCTAssertEqual(ids.flatMap { $0 }.sorted(), [1, 2, 3, 4, 5, 6])
    }

    @MainActor
    func testMacPaintsWhatArrivedWhenOneRequestFails() async throws {
        let store = DeviceStore(bridge: NoBridge(), defaults: UserDefaults(suiteName: "StateRead-\(UUID())")!,
                                briturnCloud: client(LightCloud(failing: [1]), storage()))
        let all = try lights(6)
        for light in all { store.briturnCloudDevices[light.canonicalID] = light }
        await store.refreshBriturnCloudStates(for: all.map {
            Device(id: $0.canonicalID, name: $0.name, ip: "", version: "3.3", category: "briturn", online: false)
        })
        // Only this test's lights: Bluetooth lights from other suites can reach the store too.
        let mine = Set(all.map(\.canonicalID))
        XCTAssertEqual(mine.intersection(store.briturnStatus.keys), Set(all.dropFirst(2).map(\.canonicalID)))
        XCTAssertEqual(mine.intersection(store.statusErrors.keys), Set(all.prefix(2).map(\.canonicalID)))
    }

    /// Lights 1 and 2 never confirm: the others are reported one by one while light 3 is still away.
    @MainActor
    func testMacReportsEachLightOfABrightnessSendAsItFinishes() async throws {
        let cloud = LightCloud(failing: [1], slow: [3], failsAfterCommand: true, on: true)
        let store = DeviceStore(bridge: NoBridge(), defaults: UserDefaults(suiteName: "StateRead-\(UUID())")!,
                                briturnCloud: client(cloud, storage(), parallel: 4))
        let all = try lights(8)
        let devices = all.map {
            Device(id: $0.canonicalID, name: $0.name, ip: "", version: "3.3", category: "briturn", online: true)
        }
        for light in all {
            store.briturnCloudDevices[light.canonicalID] = light
            store.cloudOnlineForTest(light.canonicalID, true)
            store.setBriturnStatus(light.canonicalID, .init(on: true, rawPower: 0x23, mode: 97, r: 128, g: 0, b: 0, w: 0))
        }
        var progress = LitProgress(total: all.count)
        var times: [Date] = []
        let failed = await store.setLitBrightness(40, in: devices) {
            progress.settle(responded: $0)
            times.append(Date())
        }
        XCTAssertEqual(failed, 2)
        XCTAssertEqual([progress.responded, progress.failed], [6, 2])
        XCTAssertEqual(times.count, all.count, "each light is reported once")
        // The slow light takes 0.3 s, the others 0.02 s: reported together at the end, there is no gap.
        XCTAssertGreaterThan(try XCTUnwrap(times.last).timeIntervalSince(times[0]), 0.1)
    }

    func testTheFastLightsAreSettledBeforeTheSlowOneAnswers() async throws {
        let cloud = LightCloud(slow: [1])
        let settled = Batches()
        let all = try lights(6)
        _ = try await client(cloud, storage()).control(devices: all, brightness: 40) { ids in
            // The slow light also holds up the read before the send, so only a read after it counts.
            await settled.add(all.filter { ids.contains($0.canonicalID) })
        }
        let order = await settled.ids
        XCTAssertEqual(order.flatMap { $0 }.sorted(), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(order.last, [1, 2], "the slow request is the last to be settled")
        XCTAssertEqual(order.count, 3)
    }

    func testAZeroSettingIsRefused() {
        let bad: [String: Any] = ["hostTemplate": "app-%s.example.invalid", "keychainService": "s", "appKey": "K",
                                  "appSecure": "S", "appVersion": "1", "appBuild": "2", "osName": "O", "osVersion": "3",
                                  "platform": "P", "sdkVersion": "4", "apiVersion": "5",
                                  "stateRead": ["lightsPerRequest": 0, "parallelRequests": 9]]
        XCTAssertThrowsError(try BriturnCloudConfig.decode(dictionary: bad))
    }
}

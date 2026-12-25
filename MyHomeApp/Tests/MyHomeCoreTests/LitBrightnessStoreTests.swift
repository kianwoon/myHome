import BriturnCloud
import Foundation
import HomeReach
import XCTest
@testable import BriturnBLE
@testable import MyHomeCore

/// Records every bridge command; `set` and `briturnset` answer ok unless told otherwise. No network.
private final class LitBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String: Any]] = []
    var failingSets = false
    /// What `status` answers, per device id; a device without one does not answer.
    var statuses: [String: [String: Any]] = [:]
    var statusViaCloud = false
    var requests: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }
    var writes: [[String: Any]] {
        requests.filter { ["set", "briturnset", "briturnsetgroup"].contains($0["cmd"] as? String ?? "") }
    }
    private func record(_ payload: [String: Any]) { lock.lock(); log.append(payload); lock.unlock() }
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        record(payload)
        if payload["cmd"] as? String == "status" {
            guard let dps = statuses[payload["id"] as? String ?? ""] else { return ["ok": false, "error": "timeout"] }
            return statusViaCloud ? ["ok": true, "dps": dps, "via": "cloud"] : ["ok": true, "dps": dps]
        }
        if failingSets, payload["cmd"] as? String == "set" { return ["ok": false, "error": "timeout"] }
        return ["ok": true]
    }
}

private struct CloudCall: Equatable {
    let ids: [String]
    let brightness: Int?
    let onlyIfOn: Bool
}

/// The "Brightness" bar writes only lights that are on, on every path.
@MainActor
final class LitBrightnessStoreTests: XCTestCase {
    private let bleKey = "ble-11111111-2222-3333-4444-555555555555"
    private var bridge: LitBridge!
    private var store: DeviceStore!
    private var cloudCalls: [CloudCall] = []
    private var bleSends: [String] = []
    private var cloudFails = false

    private let fan = Device(id: "fan", name: "Fan", ip: "192.0.2.21", version: "3.4", category: "fs", online: true,
                             spec: ControlFixtures.spec(#"""
        {"1": {"code": "switch", "type": "Boolean", "values": {}},
         "15": {"code": "light", "type": "Boolean", "values": {}},
         "16": {"code": "bright_value", "type": "Integer", "values": {"min": 10, "max": 1000, "step": 10}}}
    """#))

    override func setUpWithError() throws {
        try super.setUpWithError()
        let settings = try ReachSettings(nearbyHoldSeconds: 300, bluetoothValueFreshSeconds: 600, quietAfterDays: 30,
                                         tapBudgetSeconds: 0.5, lanFreshSeconds: 600)
        bridge = LitBridge()
        store = DeviceStore(bridge: bridge, defaults: UserDefaults(suiteName: "LitBrightness-\(UUID())")!,
                            reachConfig: ReachConfig(settings: settings, confirmReadDelaySeconds: 0.01, confirmReadAttempts: 2))
        cloudCalls = []
        bleSends = []
        cloudFails = false
        store.briturnCloudRequestHook = { [unowned self] devices, brightness, onlyIfOn in
            cloudCalls.append(CloudCall(ids: devices.map(\.canonicalID).sorted(), brightness: brightness, onlyIfOn: onlyIfOn))
        }
        store.briturnCloudControlHook = { [unowned self] devices, _ in
            if cloudFails { throw BriturnCloudError.deviceOffline }
            return Dictionary(uniqueKeysWithValues: devices.map { ($0.canonicalID, lit(true)) })
        }
        store.briturnBLESendHook = { [unowned self] key, _ in bleSends.append(key) }
        store.bleLiveHook = { _ in false }
    }

    private func lit(_ on: Bool) -> DeviceStore.BriturnState {
        DeviceStore.BriturnState(on: on, rawPower: on ? 0x23 : 0x24, mode: 97, r: 128, g: 0, b: 0, w: 0)
    }

    private func cloudLight(_ number: Int, group: String = "G", on: Bool?, online: Bool = true) throws -> Device {
        var item = try BriturnCloudDevice(json: [
            "deviceId": number, "entityType": "TCP_WF", "productId": 95, "macAddress": "aabbccddee0\(number)",
            "name": "Lamp \(number)", "entityData": ["online": online], "functionList": [["function": "RGB"]]], homeID: 1)
        item.groupName = group
        store.briturnCloudDevices[item.canonicalID] = item
        store.cloudOnlineForTest(item.canonicalID, online)
        if let on { store.setBriturnStatus(item.canonicalID, lit(on)) }
        return Device(id: item.canonicalID, name: item.name, ip: "", version: "3.3", category: "briturn",
                      group: group, online: false)
    }

    private func lanLight(on: Bool) -> Device {
        let device = Device(id: "briturn-aabbccddee09", name: "Lan", ip: "192.0.2.30", version: "3.3",
                            category: "briturn", group: "L", online: true)
        store.setBriturnStatus(device.id, lit(on))
        return device
    }

    /// A cloud-offline light next to the Mac whose newest advert says `advert`.
    private func bluetoothLight(advert: Bool, heard: Date = Date()) throws -> Device {
        let device = try cloudLight(8, on: true, online: false)
        store.bleFallbackIDs = [device.id]
        store.bleKeysByDeviceID[device.id] = [bleKey]
        store.bleLiveHook = { [bleKey] in $0 == bleKey }
        store.bleStateReadHook = { [unowned self] _ in lit(advert) }
        store.bleLastAdvertHook = { _ in heard }
        store.setRosterForTest([device])
        // Its on/off is attested by an advert heard earlier, so the bar counts it as on.
        store.applyBLEDerivedState(device.id, lit(true), source: bleKey, authoritativePower: true)
        return device
    }

    private func readFan(power: Bool, light: Bool, level: Double = 500) {
        store.setRosterForTest([fan])
        store.cloudOnlineForTest(fan.id, true)
        store.applyStatus(fan.id, decoded: ["1": .bool(power), "15": .bool(light), "16": .number(level)], via: .lan)
        bridge.statuses[fan.id] = ["1": power, "15": light, "16": level]
    }

    /// The same, the way the regular poll delivers it.
    private func pollFan(light: Bool) {
        store.applyPollBatch(dps: [fan.id: ["1": .bool(true), "15": .bool(light), "16": .number(500)]],
                             viaCloud: [fan.id: false], errors: [:])
        bridge.statuses[fan.id] = ["1": true, "15": light, "16": 500]
    }

    private func pollCloudFan(_ values: [String: DPSValue]) {
        store.applyPollBatch(dps: [cloudFan.id: values], viaCloud: [cloudFan.id: true], errors: [:])
    }

    func testPolledFanLightIsIncludedAndThenExcluded() async throws {
        store.setRosterForTest([fan])
        pollFan(light: true)
        XCTAssertEqual(store.litBrightness(in: [fan])?.ids, [fan.id])
        pollFan(light: false)
        XCTAssertNil(store.litBrightness(in: [fan]))
    }

    func testPolledCloudOnlyLightAndOfflineRead() async throws {
        store.setRosterForTest([cloudFan])
        store.cloudOnlineForTest(cloudFan.id, true)
        pollCloudFan(["20": .bool(true), "22": .number(80)])
        XCTAssertEqual(store.litBrightness(in: [cloudFan])?.ids, [cloudFan.id])
        store.cloudOnlineForTest(cloudFan.id, false)
        pollCloudFan(["20": .bool(true), "22": .number(80)])
        store.cloudOnlineForTest(cloudFan.id, true)
        XCTAssertNil(store.litBrightness(in: [cloudFan]), "the dropped read must not come back to life")
    }

    func testCloudSwitchEndsWhenANewerFullReadingLacksIt() async throws {
        store.setRosterForTest([cloudFan])
        store.cloudOnlineForTest(cloudFan.id, true)
        pollCloudFan(["20": .bool(true), "22": .number(80)])
        pollCloudFan(["22": .number(80)])
        XCTAssertNil(store.litBrightness(in: [cloudFan]))
    }

    func testPendingOffMadeHereWins() async throws {
        readFan(power: true, light: true)
        store.dpsById[fan.id]?["15"] = .bool(false)
        XCTAssertNil(store.litBrightness(in: [fan]))
    }

    func testLightTheReadBeforeTheWriteFindsOffIsLeftAlone() async throws {
        store.setRosterForTest([fan])
        pollFan(light: true)
        bridge.statuses[fan.id] = ["1": true, "15": false, "16": 500]
        let failed = await store.setLitBrightness(33, in: [fan])
        XCTAssertEqual(failed, 0)
        XCTAssertTrue(bridge.writes.isEmpty)
        XCTAssertNil(store.litBrightness(in: [fan]), "the read is recorded")
    }

    func testNoAnswerBeforeTheWriteIsAFailureAndSendsNothing() async throws {
        store.setRosterForTest([fan])
        pollFan(light: true)
        bridge.statuses = [:]
        let failed = await store.setLitBrightness(33, in: [fan])
        XCTAssertEqual(failed, 1)
        XCTAssertTrue(bridge.writes.isEmpty)
    }

    func testBluetoothFallbackAfterAFailedCloudCallUsesTheAdvertFromBeforeIt() async throws {
        let device = try cloudLight(1, on: true)
        store.setRosterForTest([device])
        store.bleKeysByDeviceID[device.id] = [bleKey]
        store.bleFallbackIDs = [device.id]
        store.bleStateReadHook = { [unowned self] _ in lit(true) }
        let heard = Date()
        store.bleLastAdvertHook = { _ in heard }
        store.bleLiveHook = { [bleKey] in $0 == bleKey }
        cloudFails = true
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(cloudCalls.count, 1)
        XCTAssertEqual(bleSends, [bleKey])
    }

    func testSecondWriteWaitsForANewerAdvert() async throws {
        var heard = Date()
        let device = try bluetoothLight(advert: true)
        store.setRosterForTest([device])
        store.bleLastAdvertHook = { _ in heard }
        store.lastUserWriteAt[device.id] = Date()
        Task { @MainActor in heard = Date() }
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(bleSends, [bleKey])
    }

    /// A fan light with no data point 1: its light is dp 20 and it is read through the cloud.
    private let cloudFan = Device(id: "cloud-fan", name: "Cloud fan", ip: "", version: "3.4", category: "fsd", online: true,
                                  spec: ControlFixtures.spec(#"""
        {"20": {"code": "switch_led", "type": "Boolean", "values": {}},
         "22": {"code": "bright_value", "type": "Integer", "values": {"min": 1, "max": 100, "step": 10}},
         "60": {"code": "fan_switch", "type": "Boolean", "values": {}}}
    """#))

    // MARK: - Cloud

    func testOffAndUnknownCloudLightsAreNeverSent() async throws {
        let on = try cloudLight(1, on: true)
        let off = try cloudLight(2, on: false)
        let unknown = try cloudLight(3, on: nil)
        let devices = [on, off, unknown]
        store.setRosterForTest(devices)
        XCTAssertEqual(store.litBrightness(in: devices)?.ids, [on.id])
        let failed = await store.setLitBrightness(40, in: devices)
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(cloudCalls, [CloudCall(ids: [on.id], brightness: 40, onlyIfOn: true)])
        XCTAssertTrue(bleSends.isEmpty)
        XCTAssertTrue(bridge.writes.isEmpty)
    }

    func testNothingIsSentWhenNoLightIsOn() async throws {
        let off = try cloudLight(1, on: false)
        store.setRosterForTest([off])
        XCTAssertNil(store.litBrightness(in: [off]))
        let failed = await store.setLitBrightness(40, in: [off])
        XCTAssertEqual(failed, 0)
        XCTAssertTrue(cloudCalls.isEmpty)
    }

    func testALightThePreReadFindsOffIsNotAFailure() async throws {
        let on = try cloudLight(1, on: true)
        store.setRosterForTest([on])
        store.briturnCloudControlHook = { [unowned self] devices, _ in
            Dictionary(uniqueKeysWithValues: devices.map { ($0.canonicalID, lit(false)) })
        }
        let failed = await store.setLitBrightness(40, in: [on])
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(store.power(for: on), false)
    }

    func testFailedCloudCallCountsEveryLitLight() async throws {
        let devices = [try cloudLight(1, on: true), try cloudLight(2, on: true)]
        store.setRosterForTest(devices)
        cloudFails = true
        let failed = await store.setLitBrightness(40, in: devices)
        XCTAssertEqual(failed, 2)
        XCTAssertTrue(bleSends.isEmpty)
    }

    // MARK: - Bluetooth

    func testBluetoothLightWhoseAdvertSaysOnIsSent() async throws {
        let device = try bluetoothLight(advert: true)
        store.setRosterForTest([device])
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(bleSends, [bleKey])
        XCTAssertTrue(cloudCalls.isEmpty)
    }

    func testBluetoothLightWhoseAdvertSaysOffIsSkipped() async throws {
        let device = try bluetoothLight(advert: false)
        store.setRosterForTest([device])
        XCTAssertEqual(store.litBrightness(in: [device])?.ids, [device.id])
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 0)
        XCTAssertTrue(bleSends.isEmpty)
    }

    func testBluetoothAdvertOlderThanTheLastWriteIsNotTrusted() async throws {
        let device = try bluetoothLight(advert: true, heard: Date().addingTimeInterval(-5))
        store.setRosterForTest([device])
        store.lastUserWriteAt[device.id] = Date()
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 1)
        XCTAssertTrue(bleSends.isEmpty)
    }

    // MARK: - LAN only

    func testLANLightIsReadFirstAndNotSentWhenItReadsOffOrNotAtAll() async throws {
        let device = lanLight(on: true)
        store.setRosterForTest([device])
        store.briturnLANReadHook = { _ in nil }
        let silent = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(silent, 1)
        XCTAssertTrue(bridge.writes.isEmpty)
        store.briturnLANReadHook = { [unowned self] _ in await lit(false) }
        let off = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(off, 0)
        XCTAssertTrue(bridge.writes.isEmpty)
    }

    func testLANLightThatReadsOnGetsBrightnessOnly() async throws {
        let device = lanLight(on: true)
        store.setRosterForTest([device])
        store.briturnLANReadHook = { [unowned self] _ in await lit(true) }
        let failed = await store.setLitBrightness(40, in: [device])
        XCTAssertEqual(failed, 0)
        let write = try XCTUnwrap(bridge.writes.first)
        XCTAssertEqual(bridge.writes.count, 1)
        XCTAssertEqual(write["cmd"] as? String, "briturnset")
        XCTAssertEqual(write["brightness"] as? Int, 40)
        XCTAssertNil(write["on"])
    }

    // MARK: - Tuya

    func testFanWithItsLightOnGetsTheLightsDatapoint() async throws {
        readFan(power: false, light: true)
        XCTAssertEqual(store.litBrightness(in: [fan])?.average, 50)
        let failed = await store.setLitBrightness(33, in: [fan])
        XCTAssertEqual(failed, 0)
        let dps = try XCTUnwrap(bridge.writes.first?["dps"] as? [String: Any])
        XCTAssertEqual(Array(dps.keys), ["16"])
        XCTAssertEqual(dps["16"] as? Int, 330)
    }

    // MARK: - A fan's light counts as the fan being on

    private var writtenDps: [[String: Bool]] {
        bridge.writes.compactMap { ($0["dps"] as? [String: Any])?.compactMapValues { $0 as? Bool } }
    }

    func testFanIsOnWhileItsLightIsAndOffSwitchesOnlyTheLight() async {
        readFan(power: false, light: false)
        let before = store.onCount
        readFan(power: false, light: true)
        XCTAssertTrue(store.homeIsOn(fan))
        XCTAssertTrue(store.homeTurnsOffWithRoom(fan))
        XCTAssertTrue(store.tileIconToggles(fan))
        // Not an absolute count: other suites' Bluetooth lights reach every store in the process.
        XCTAssertEqual(store.onCount, before + 1)
        _ = await store.turnAllOff(fan)
        XCTAssertEqual(writtenDps, [["15": false]], "the fan is off already")
    }

    func testOffSwitchesTheFanAndItsLight() async {
        readFan(power: true, light: true)
        _ = await store.turnAllOff(fan)
        XCTAssertTrue(writtenDps.contains(["15": false]))
        XCTAssertTrue(writtenDps.contains(["1": false]))
    }

    func testFanWithItsLightOffIsUnchanged() async {
        readFan(power: false, light: false)
        XCTAssertFalse(store.homeIsOn(fan))
        readFan(power: true, light: false)
        XCTAssertTrue(store.homeIsOn(fan))
        XCTAssertFalse(store.ownLightIsOn(fan))
        _ = await store.turnAllOff(fan)
        XCTAssertEqual(writtenDps, [["1": false]])
    }

    /// A fan light: data point 20 is its light, 60 its fan, and it has no data point 1.
    private func readFanLight(fan: Bool, light: Bool) {
        store.setRosterForTest([cloudFan])
        store.cloudOnlineForTest(cloudFan.id, true)
        store.applyStatus(cloudFan.id, decoded: ["20": .bool(light), "22": .number(80), "60": .bool(fan)], viaCloud: true)
    }

    func testFanLightIsSwitchedByItsFanSwitch() async {
        readFanLight(fan: false, light: true)
        XCTAssertTrue(store.homeIsOn(cloudFan))
        XCTAssertEqual(store.power(for: cloudFan), false)
        XCTAssertEqual(store.onlyLightOnText(cloudFan), "Light on")
        _ = await store.turnAllOff(cloudFan)
        XCTAssertEqual(writtenDps, [["20": false]], "the fan is off already")
    }

    func testRunningFanLightIsOnAndGoesOffWhole() async {
        readFanLight(fan: true, light: false)
        XCTAssertTrue(store.homeIsOn(cloudFan))
        XCTAssertNil(store.onlyLightOnText(cloudFan))
        readFanLight(fan: true, light: true)
        _ = await store.turnAllOff(cloudFan)
        XCTAssertEqual(Set(writtenDps.flatMap(\.keys)), ["20", "60"], "never data point 1")
    }

    /// The fan is known to be off and its light has no reading: it may be on, so off is sent to it.
    func testOffReachesALightWithNoReading() async {
        store.setRosterForTest([cloudFan])
        store.cloudOnlineForTest(cloudFan.id, true)
        store.applyStatus(cloudFan.id, decoded: ["60": .bool(false)], viaCloud: true)
        XCTAssertFalse(store.homeIsOn(cloudFan))
        XCTAssertTrue(store.homeTurnsOffWithRoom(cloudFan))
        _ = await store.turnAllOff(cloudFan)
        XCTAssertEqual(writtenDps, [["20": false]])
    }

    func testStartingAFanLightLeavesItsLightAlone() async {
        readFanLight(fan: false, light: true)
        _ = await store.toggle(cloudFan, to: true)
        XCTAssertEqual(writtenDps, [["60": true]])
    }

    func testRunningFanWithItsLightOffIsLeftAlone() async throws {
        readFan(power: true, light: false)
        XCTAssertNil(store.litBrightness(in: [fan]))
        let failed = await store.setLitBrightness(33, in: [fan])
        XCTAssertEqual(failed, 0)
        XCTAssertTrue(bridge.writes.isEmpty)
    }

    func testLightWithoutTheUsualPowerDatapointCountsWhileTheCloudIsOnline() async throws {
        store.setRosterForTest([cloudFan])
        store.cloudOnlineForTest(cloudFan.id, true)
        let values: [String: DPSValue] = ["20": .bool(true), "22": .number(80), "60": .bool(false)]
        store.applyStatus(cloudFan.id, decoded: values, viaCloud: true)
        bridge.statuses[cloudFan.id] = ["20": true, "22": 80, "60": false]
        bridge.statusViaCloud = true
        XCTAssertEqual(store.litBrightness(in: [cloudFan])?.average, 80)
        let failed = await store.setLitBrightness(37, in: [cloudFan])
        XCTAssertEqual(failed, 0)
        let dps = try XCTUnwrap(bridge.writes.first?["dps"] as? [String: Any])
        XCTAssertEqual(dps["22"] as? Int, 40)
        XCTAssertEqual(dps.count, 1)
        // Offline, the cloud's old value is not a reading any more.
        store.cloudOnlineForTest(cloudFan.id, false)
        XCTAssertNil(store.litBrightness(in: [cloudFan]))
    }

    func testTuyaLightWithNoLiveReadIsNotOn() async throws {
        store.setRosterForTest([fan])
        store.cloudOnlineForTest(fan.id, true)
        store.dpsById[fan.id] = ["1": .bool(true), "15": .bool(true), "16": .number(500)]
        XCTAssertNil(store.litBrightness(in: [fan]))
        await store.setLitBrightness(33, in: [fan])
        XCTAssertTrue(bridge.writes.isEmpty)
    }

    func testFailedTuyaWriteIsCounted() async throws {
        readFan(power: true, light: true)
        bridge.failingSets = true
        let failed = await store.setLitBrightness(33, in: [fan])
        XCTAssertEqual(failed, 1)
    }

    // MARK: - Group slider

    func testGroupSliderReachesOnlyLitMembersWhileOneIsOn() async throws {
        let on = try cloudLight(1, on: true)
        _ = try cloudLight(2, on: false)
        store.rebuildBriturnRoster()
        XCTAssertEqual(store.members(of: "G").count, 2)
        let done = await store.setGroupBrightness("G", 60)
        XCTAssertTrue(done)
        XCTAssertEqual(cloudCalls, [CloudCall(ids: [on.id], brightness: 60, onlyIfOn: true)])
    }

    func testGroupSliderReachesEveryMemberWhileAllAreOff() async throws {
        let first = try cloudLight(1, on: false)
        let second = try cloudLight(2, on: false)
        store.rebuildBriturnRoster()
        let done = await store.setGroupBrightness("G", 60)
        XCTAssertTrue(done)
        XCTAssertEqual(cloudCalls, [CloudCall(ids: [first.id, second.id].sorted(), brightness: 60, onlyIfOn: false)])
    }
}

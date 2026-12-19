import Foundation
import HomeReach
import NativeBackend
import XCTest
@testable import MyHomeCore

/// A bridge that answers from a script and remembers every request. No network, no radio.
private final class ScriptBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [[String: Any]] = []
    var handler: @Sendable ([String: Any]) -> [String: Any] = { _ in ["ok": true] }

    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        lock.lock(); requests.append(payload); let answer = handler; lock.unlock()
        return answer(payload)
    }

    var commands: [String] { lock.lock(); defer { lock.unlock() }; return requests.compactMap { $0["cmd"] as? String } }
    func count(_ command: String) -> Int { commands.filter { $0 == command }.count }
}

/// A bridge `set` reply that says which paths it tried and how each ended.
private func setReply(_ attempts: [(String, String)], ok: Bool, via: String? = nil) -> [String: Any] {
    var reply: [String: Any] = ["ok": ok,
                                NativeBridge.setAttemptsKey: attempts.map { [NativeBridge.attemptPathKey: $0.0, NativeBridge.attemptResultKey: $0.1] }]
    if let via { reply["via"] = via }
    if ok { reply["dps"] = ["1": true] }
    return reply
}

/// What the Mac window may claim about a plain Tuya device, and what a tap does (design R3 to R5).
@MainActor
final class TuyaReachStoreTests: XCTestCase {
    private let heater = Device(id: "heater", name: "Heater", ip: "192.0.2.11", version: "3.4", category: "kg", online: true)
    private let fan = Device(id: "fan", name: "Living Fan", ip: "192.0.2.12", version: "3.4", category: "fs", online: true)
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func config(confirmAttempts: Int = 2) throws -> ReachConfig {
        let settings = try ReachSettings(nearbyHoldSeconds: 300, bluetoothValueFreshSeconds: 600, quietAfterDays: 30,
                                         tapBudgetSeconds: 20, lanFreshSeconds: 600)
        return ReachConfig(settings: settings, confirmReadDelaySeconds: 0.01, confirmReadAttempts: confirmAttempts)
    }

    private func make(bridge: ScriptBridge = ScriptBridge(), devices: [Device]? = nil, reach: ReachConfig?? = nil,
                      defaults: UserDefaults? = nil) throws -> DeviceStore {
        let store = DeviceStore(bridge: bridge, defaults: defaults ?? UserDefaults(suiteName: "TuyaReachStore-\(UUID())")!,
                                reachConfig: try reach ?? config())
        store.setRosterForTest(devices ?? [heater, fan])
        store.tuyaReach.now = { [unowned self] in self.clock }
        return store
    }

    // MARK: - No blind toggle

    /// The Heater: the cloud says offline and kept "on" at its last report. Its tile must not toggle,
    /// it is not "on", and it is counted as unknown, never as off.
    func testUnknownTuyaTileTapNeverWrites() throws {
        let bridge = ScriptBridge()
        let store = try make(bridge: bridge)
        store.cloudOnlineForTest("heater", false)
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": clock.addingTimeInterval(-86_400).timeIntervalSince1970 * 1000,
                                                              "power": true]]])
        XCTAssertFalse(store.tileIconToggles(heater), "a value that is not live never toggles from the tile")
        XCTAssertFalse(store.homeIsOn(heater), "a stale on is not on")
        XCTAssertNil(store.power(for: heater), "voice and the agent read no power either")
        XCTAssertEqual(store.homeUnknownCount([heater]), 1)
        XCTAssertTrue(bridge.commands.isEmpty, "reading the decision sends nothing")
        guard case .was(true, _, .lastReport) = store.tuyaPower(heater) else { return XCTFail("\(store.tuyaPower(heater))") }
    }

    /// An unknown value offers separate Turn on / Turn off buttons (an explicit choice), never a switch.
    func testUnknownPowerOffersButtonsNotASwitch() throws {
        let store = try make()
        XCTAssertEqual(store.tuyaPower(heater).tileTapAction, .openDetails)
        XCTAssertNotEqual(store.tuyaPower(heater).controlStyle, .toggle)
        store.cloudOnlineForTest("fan", true)
        store.noteTuyaRead("fan", power: false, via: .lan)
        XCTAssertEqual(store.tuyaPower(fan).tileTapAction, .toggle)
        XCTAssertEqual(store.tuyaPower(fan).controlStyle, .toggle)
    }

    /// The shipped Info.plist must decode, or every Tuya device would read as unknown forever.
    func testShippedReachSettingsDecode() throws {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Xcode/Info.plist")
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), options: [], format: nil) as? [String: Any])
        let section = try XCTUnwrap(root["NativeBackend"] as? [String: Any])
        let reach = try XCTUnwrap(section[HomeBridgeFactory.reachKey] as? [String: Any])
        let decoded = try ReachConfig.decode(reach)
        XCTAssertGreaterThan(decoded.settings.tapBudgetSeconds, 0)
        XCTAssertGreaterThan(decoded.confirmReadAttempts, 0)
        XCTAssertLessThan(decoded.confirmReadDelaySeconds * Double(decoded.confirmReadAttempts), decoded.settings.tapBudgetSeconds)
    }

    func testTileTogglesOnlyOnceTheValueIsLive() throws {
        let store = try make()
        XCTAssertFalse(store.tileIconToggles(fan), "nothing known yet")
        store.cloudOnlineForTest("fan", true)
        store.noteTuyaRead("fan", power: true, via: .lan)
        XCTAssertTrue(store.tileIconToggles(fan))
        XCTAssertTrue(store.homeIsOn(fan))
        XCTAssertEqual(store.power(for: fan), true)
        clock = clock.addingTimeInterval(601)   // the LAN read is no longer fresh and the cloud knows nothing
        store.cloudOnlineForTest("fan", false)
        XCTAssertFalse(store.tileIconToggles(fan))
    }

    func testWithoutReachSettingsNothingIsEverKnown() throws {
        let store = try make(reach: .some(nil))
        store.cloudOnlineForTest("fan", true)
        store.noteTuyaRead("fan", power: true, via: .lan)
        XCTAssertEqual(store.tuyaPower(fan), .unknown)
        XCTAssertFalse(store.tileIconToggles(fan))
        XCTAssertFalse(store.homeIsOn(fan))
        XCTAssertEqual(store.tuyaTileStatus(fan), .power(ReachText(.unknown).string, live: false))
    }

    func testCountsTreatUnknownAsNotOn() throws {
        let store = try make()
        store.cloudOnlineForTest("fan", true)
        store.noteTuyaRead("fan", power: true, via: .lan)   // live on
        // The heater: nothing known.
        XCTAssertEqual(store.onCount, 1)
        XCTAssertEqual(store.homeUnknownCount([heater, fan]), 1)
        XCTAssertEqual(store.homeUnknownText([heater, fan]), "1 unknown")
        XCTAssertNil(store.homeUnknownText([fan]))
    }

    /// "Turn Room Off" is an explicit Off: it includes a device whose power is unknown (never a blind toggle),
    /// and leaves out one that is live off.
    func testTurnRoomOffIncludesUnknownDevicesButNotOnesThatAreLiveOff() throws {
        let store = try make()
        let entries = store.devices.map { HomeEntry.device($0) }
        func targets() -> [String] {
            HomeEntryQueries.entriesToTurnOff(in: entries) { entry in entry.members.contains { store.homeTurnsOffWithRoom($0) } }
                .flatMap(\.members).map(\.id)
        }
        store.cloudOnlineForTest("fan", true)
        store.noteTuyaRead("fan", power: true, via: .lan)
        XCTAssertEqual(targets(), ["heater", "fan"], "the unknown heater gets an explicit Off, the live-on fan too")
        store.noteTuyaRead("fan", power: false, via: .lan)
        XCTAssertEqual(targets(), ["heater"], "a fan that is live off is already off")
    }

    /// A device whose spec is known and has no power switch (a sensor) is never sent an Off.
    func testTurnRoomOffNeverWritesToASensor() throws {
        let sensor = try JSONDecoder().decode(Device.self, from: Data(
            #"{"id":"sensor","name":"Temp","ip":"192.0.2.13","version":"3.4","category":"wsdcg","online":true,"spec":{"2":{"code":"va_temperature","type":"Integer"}}}"#.utf8))
        let store = try make(devices: [sensor])
        XCTAssertFalse(store.homeTurnsOffWithRoom(sensor))
    }

    // MARK: - Taps

    func testConfirmedLANTapIsDoneAndLive() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] _ in setReply([("lan", "confirmed")], ok: true) }
        let store = try make(bridge: bridge)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(store.tuyaPower(heater), .live(true, via: .lan))
        XCTAssertNil(store.tuyaTapResultText(heater))
        XCTAssertFalse(store.isTrying(heater))
    }

    /// A Bluetooth reply is the device's own word, but it is not the LAN: it must not make the device "ready on Wi-Fi".
    func testBluetoothConfirmedTapIsABluetoothReadNotALANAnswer() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] _ in setReply([("bluetooth", "confirmed")], ok: true, via: "bluetooth") }
        let store = try make(bridge: bridge)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(store.tuyaPower(heater), .live(true, via: .bluetooth))
        XCTAssertNil(store.reachFacts(for: heater).lanAnsweredAt)
        XCTAssertNotEqual(store.reachAssessment(for: heater)?.state, .readyLAN)
    }

    func testBluetoothSentButNotConfirmedLeavesTheValueUnknown() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] _ in setReply([("bluetooth", "notConfirmed")], ok: false) }
        let store = try make(bridge: bridge)
        store.noteTuyaRead("heater", power: false, via: .bluetooth)   // it was off a moment ago
        clock = clock.addingTimeInterval(1)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .sentNotConfirmed(via: .bluetooth))
        XCTAssertEqual(store.tuyaPower(heater), .unknown, "never the value we asked for, and the older read is discarded")
        XCTAssertEqual(store.tuyaTapResultText(heater)?.key, .tapResultSentNotConfirmed)
        XCTAssertFalse(store.tileIconToggles(heater))
        XCTAssertEqual(bridge.count("status"), 0, "no extra read after a Bluetooth write (R7)")
    }

    func testNothingReachedListsThePathsTried() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] _ in setReply([("bluetooth", "failed"), ("cloud", "failed")], ok: false) }
        let store = try make(bridge: bridge)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .didNotRespond(tried: [.bluetooth, .cloud]))
        let text = try XCTUnwrap(store.tuyaTapResultText(heater))
        XCTAssertEqual(text.key, .tapResultFailed)
        XCTAssertNotNil(store.reachFacts(for: heater).lastProbeFailedAt)
    }

    func testNoReplyAtAllIsNotRespondingNotAnEmptyList() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { _ in ["ok": false] }
        let store = try make(bridge: bridge)
        let outcome = await store.tuyaTap(heater, on: false)
        XCTAssertEqual(outcome, .didNotRespond(tried: []))
        XCTAssertEqual(store.tuyaTapResultText(heater)?.key, .notResponding)
    }

    /// A cloud publish that was accepted is only "sent": a read-back that shows the value makes it done.
    func testCloudAcceptedThenReadBackSeenIsDone() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] payload in
            payload["cmd"] as? String == "set" ? setReply([("cloud", "notConfirmed")], ok: true, via: "cloud") : ["ok": true, "dps": ["1": true], "via": "cloud"]
        }
        let store = try make(bridge: bridge)
        store.cloudOnlineForTest("heater", true)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .done)
        XCTAssertGreaterThanOrEqual(bridge.count("status"), 1)
        XCTAssertEqual(store.tuyaPower(heater), .live(true, via: .cloud))
    }

    func testCloudAcceptedButNeverSeenStaysSentNotConfirmed() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { [self] payload in
            payload["cmd"] as? String == "set" ? setReply([("cloud", "notConfirmed")], ok: true, via: "cloud") : ["ok": true, "dps": ["1": false], "via": "cloud"]
        }
        let store = try make(bridge: bridge, reach: .some(try config(confirmAttempts: 2)))
        store.cloudOnlineForTest("heater", true)
        let outcome = await store.tuyaTap(heater, on: true)
        XCTAssertEqual(outcome, .sentNotConfirmed(via: .cloud))
        XCTAssertEqual(bridge.count("status"), 2, "the read-backs are bounded by confirmReadAttempts")
        XCTAssertEqual(store.tuyaPower(heater), .unknown)
    }

    // MARK: - Check again

    func testCheckAgainReadsBluetoothOnlyWhenTheDeviceIsHeard() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { payload in
            switch payload["cmd"] as? String {
            case "status": return ["ok": false, "error": "no answer"]
            case "cloudstatus": return ["ok": true, "status": ["heater": false]]
            default: return ["ok": true, "dps": ["1": false], "via": "bluetooth"]
            }
        }
        let store = try make(bridge: bridge)
        await store.tuyaCheckAgain(heater)
        XCTAssertEqual(bridge.count(NativeBridge.bluetoothStatusCommand), 0, "not heard: no Bluetooth read")
        XCTAssertNotNil(store.reachFacts(for: heater).lastProbeFailedAt, "nothing answered")
        store.setTuyaNearbyForTest(["heater"])
        await store.tuyaCheckAgain(heater)
        XCTAssertEqual(bridge.count(NativeBridge.bluetoothStatusCommand), 1)
        XCTAssertEqual(store.tuyaPower(heater), .live(false, via: .bluetooth))
        XCTAssertFalse(store.tuyaReach.probing.contains("heater"))
    }

    func testPollNeverReadsBluetooth() async throws {
        let bridge = ScriptBridge()
        bridge.handler = { _ in ["ok": true, NativeBridge.nearbyReplyKey: ["heater"], "dps": ["1": true]] }
        let store = try make(bridge: bridge)
        await store.pollCycle()
        XCTAssertEqual(bridge.count(NativeBridge.bluetoothStatusCommand), 0, "R7: Bluetooth is read only on demand")
    }

    // MARK: - Facts

    func testNearbyReplyFeedsTheLastHeardTime() async throws {
        let bridge = ScriptBridge()
        let heard = clock.addingTimeInterval(-120)
        bridge.handler = { _ in ["ok": true, NativeBridge.nearbyReplyKey: ["heater"],
                                 NativeBridge.nearbyHeardKey: ["heater": heard.timeIntervalSince1970]] }
        let store = try make(bridge: bridge)
        await store.refreshTuyaNearby()
        XCTAssertEqual(store.reachFacts(for: heater).bluetoothHeardAt, heard)
    }

    func testCloudReportFeedsLastReportAndKeptPower() throws {
        let store = try make()
        store.cloudOnlineForTest("heater", false)
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": 1_797_163_439_827, "power": true]]])
        let facts = store.reachFacts(for: heater)
        XCTAssertEqual(facts.cloudLastReport, Date(timeIntervalSince1970: 1_797_163_439.827))
        XCTAssertEqual(facts.cloudKeptPower, true)
        XCTAssertEqual(facts.cloudOnline, false)
    }

    /// The cloud keeps an offline device's last value: reading it back is not a read of the device.
    func testACloudReadOfAnOfflineDeviceIsNotOurRead() throws {
        let store = try make()
        store.cloudOnlineForTest("heater", false)
        store.noteTuyaRead("heater", power: true, via: .cloud)
        XCTAssertNil(store.reachFacts(for: heater).ourRead)
        XCTAssertEqual(store.tuyaPower(heater), .unknown)
    }

    // MARK: - Reach log

    func testReachDecisionIsLoggedOnlyWhenItChanges() throws {
        let store = try make(devices: [heater])
        var lines: [String] = []
        store.tuyaReach.log = { lines.append($0) }
        store.recomputeTuyaReach()
        store.recomputeTuyaReach()
        XCTAssertEqual(lines.count, 1, "the same decision is not logged twice")
        XCTAssertTrue(lines[0].contains("id=heater"), lines[0])
        XCTAssertTrue(lines[0].contains("state=checking"), lines[0])
        store.cloudOnlineForTest("heater", false)
        let anHourAgo = clock.addingTimeInterval(-3600).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": anHourAgo, "power": true]]])
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("state=notResponding"), lines[1])
        XCTAssertTrue(lines[1].contains("cloud=false"), lines[1])
        clock = clock.addingTimeInterval(1)
        store.recomputeTuyaReach()
        XCTAssertEqual(lines.count, 2, "time passing alone changes nothing")
    }

    func testAHoldThatRanOutIsLoggedByTheNextPoll() throws {
        let store = try make(devices: [heater])
        var lines: [String] = []
        store.tuyaReach.log = { lines.append($0) }
        store.cloudOnlineForTest("heater", false)
        store.tuyaReach.live.heard["heater"] = clock
        store.recomputeTuyaReach()
        XCTAssertTrue(lines.last?.contains("state=nearby") == true, "\(lines)")
        clock = clock.addingTimeInterval(301)
        store.recomputeTuyaReach()
        XCTAssertTrue(lines.last?.contains("state=notResponding") == true, "\(lines)")
    }

    // MARK: - Hide from Home

    func testHideIsPersistedAndTheDeviceStaysInSettings() throws {
        let defaults = UserDefaults(suiteName: "TuyaReachHide-\(UUID())")!
        let store = try make(defaults: defaults)
        store.hideFromHome(heater)
        XCTAssertFalse(store.homeDevices.contains(heater))
        XCTAssertTrue(store.devices.contains(heater), "Settings still lists it")
        let again = try make(defaults: defaults)
        XCTAssertTrue(again.isHiddenFromHome(heater), "persisted")
        again.showInHome(heater)
        XCTAssertTrue(again.homeDevices.contains(heater))
        XCTAssertFalse(try make(defaults: defaults).isHiddenFromHome(heater), "and the unhide is persisted too")
    }

    func testAHiddenDeviceReturnsWhenTheCloudHearsFromItAgain() throws {
        let defaults = UserDefaults(suiteName: "TuyaReachReturn-\(UUID())")!
        let store = try make(defaults: defaults)
        store.hideFromHome(heater)
        let before = clock.addingTimeInterval(-60).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": before]]])
        XCTAssertTrue(store.isHiddenFromHome(heater), "an older report does not bring it back")
        let after = clock.addingTimeInterval(60).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": after]]])
        XCTAssertFalse(store.isHiddenFromHome(heater))
        XCTAssertTrue(store.homeDevices.contains(heater))
        XCTAssertFalse(try make(defaults: defaults).isHiddenFromHome(heater), "the stored hide is released")
    }

    func testHideIsOfferedOnlyOnceTheDeviceHasGoneQuiet() throws {
        let store = try make()
        store.cloudOnlineForTest("heater", false)
        let old = clock.addingTimeInterval(-31 * 86_400).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": old]]])
        XCTAssertTrue(store.offersHideFromHome(heater))
        XCTAssertFalse(store.offersHideFromHome(fan))
    }

    func testQuietDevicesGoLastAndTheRestKeepTheirOrder() throws {
        let store = try make()
        let rows: [HomeEntry] = [.device(heater), .device(fan)]
        XCTAssertEqual(store.quietLast(rows).map(\.id), rows.map(\.id), "no quiet device: order unchanged")
        store.cloudOnlineForTest("heater", false)
        let old = clock.addingTimeInterval(-31 * 86_400).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": old]]])
        XCTAssertEqual(store.quietLast(rows).map(\.id), [rows[1].id, rows[0].id], "the quiet heater goes last")
        let fresh = clock.addingTimeInterval(60).timeIntervalSince1970 * 1000
        store.applyCloudReports(from: ["reports": ["heater": ["lastReportMs": fresh]]])
        store.cloudOnlineForTest("heater", true)
        XCTAssertEqual(store.quietLast(rows).map(\.id), rows.map(\.id), "a device that wakes goes back")
    }

    // MARK: - Panel lines

    func testConnectionSectionIsCollapsedWhenReadyAndExpandedOtherwise() throws {
        let store = try make()
        store.cloudOnlineForTest("fan", true)
        XCTAssertTrue(store.tuyaConnectionIsReady(fan))
        XCTAssertEqual(store.tuyaPageStatus(fan), ReachText(.connected, [.text(ReachText(.pathCloud).string)]).string)
        XCTAssertTrue(store.tuyaWhatToTry(fan).isEmpty)
        store.cloudOnlineForTest("heater", false)
        XCTAssertFalse(store.tuyaConnectionIsReady(heater))
        let tries = store.tuyaWhatToTry(heater)
        XCTAssertTrue(tries.contains(ReachText(.tryUsePhone).string))
        XCTAssertTrue(tries.contains(ReachText(.tryRejoin).string))
        XCTAssertFalse(tries.contains(ReachText(.tryCloser).string), "move closer is for a phone, not a Mac")
    }
}

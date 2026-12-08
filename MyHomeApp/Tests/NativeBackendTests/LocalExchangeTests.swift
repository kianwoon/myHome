import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

final class LocalExchangeTests: XCTestCase {
    private let oldIP = "192.0.2.10"
    private let newIP = "192.0.2.77"
    private let mac = "aa:bb:cc:00:11:22"

    private struct Rig {
        let exchange: LocalExchange
        let wire: FakeWire
        let roster: DeviceRoster
        let arp: FakeARP
        let sweeper: FakeSweeper
        let recovery: LANRecovery
        let clock: TestClock
    }

    private func rig(devices: [TuyaJSON], arp table: [ARPEntry] = [], maxConcurrent: Int = 8) throws -> Rig {
        let config = Fixture.config(maxConcurrent: maxConcurrent)
        let roster = try Fixture.roster(self, devices: devices)
        let clock = TestClock()
        let arp = FakeARP(table)
        let sweeper = FakeSweeper()
        let wire = FakeWire()
        let recovery = LANRecovery(config: config.recovery, arp: arp, sweeper: sweeper, roster: roster, clock: clock.reader)
        let health = LocalHealth(config: config.health, clock: clock.reader)
        let exchange = LocalExchange(config: config, roster: roster, recovery: recovery, health: health,
                                     makeDevice: wire.factory, clock: clock.reader)
        return Rig(exchange: exchange, wire: wire, roster: roster, arp: arp, sweeper: sweeper, recovery: recovery,
                   clock: clock)
    }

    private func lamp(ip: String? = "192.0.2.10", key: String? = "0123456789abcdef", version: String? = "3.5",
                      mac: String? = "aa:bb:cc:00:11:22") -> TuyaJSON {
        Fixture.device(id: "lamp", ip: ip, key: key, version: version, mac: mac)
    }

    // MARK: - No local path

    func testDevicesWithoutAPathAreTypedAndNeverTouchTheWire() async throws {
        let rig = try rig(devices: [lamp(ip: nil), lamp(ip: "", mac: nil).replacingID("noip2"),
                                    lamp(key: nil).replacingID("nokey"),
                                    lamp(version: "3.3").replacingID("old"),
                                    lamp(version: nil).replacingID("nover"), lamp().replacingID("fine")])
        let cases: [(String, NoLocalPathReason)] = [("lamp", .noAddress), ("noip2", .noAddress), ("nokey", .noKey),
                                                    ("old", .unsupportedVersion("3.3")),
                                                    ("nover", .unsupportedVersion(nil)), ("ghost", .unknownDevice)]
        for (id, reason) in cases {
            let statusResult = await rig.exchange.status(id: id)
            XCTAssertEqual(statusResult, .noLocalPath(reason), id)
            let setResult = await rig.exchange.set(id: id, dps: ["1": .bool(true)])
            XCTAssertEqual(setResult, .noLocalPath(reason), id)
        }
        XCTAssertTrue(rig.wire.callsSnapshot().isEmpty)
        XCTAssertFalse(rig.exchange.shouldSkipLocal("nokey"), "a keyless device never arms the 914 backoff")
    }

    func testTheLocalKeyNeverShowsInAnyTextRepresentation() {
        let secret = "0123456789abcdef"
        let target = LocalTarget(id: "lamp", ip: oldIP, key: secret, version: .v35)
        let entry = RosterEntry(TuyaJSONObject([("id", .string("lamp")), ("key", .string(secret))]))
        var dumped = ""
        dump(target, to: &dumped)
        dump(entry, to: &dumped)
        let texts = [String(describing: target), String(reflecting: target), "\(target)",
                     String(describing: entry), String(reflecting: entry), dumped]
        for text in texts { XCTAssertFalse(text.contains(secret), text) }
        XCTAssertTrue(String(describing: target).contains("lamp"))
    }

    // MARK: - Status

    func testStatusReturnsTheDeviceDPS() async throws {
        let rig = try rig(devices: [lamp()])
        rig.wire.script(status: oldIP, [.success(["20": .bool(true), "21": "white"])])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .ok(["20": .bool(true), "21": "white"]))
        XCTAssertEqual(rig.wire.callsSnapshot(), [FakeWire.Call(ip: oldIP, id: "lamp", op: .status)])
    }

    func testTheWireSeesTheRosterAddressKeyAndVersion() async throws {
        let seen = SeenTargets()
        let rig = try rig(devices: [lamp(version: "3.4")])
        let exchange = LocalExchange(config: Fixture.config(), roster: rig.roster, recovery: rig.recovery,
                                     health: rig.exchange.health,
                                     makeDevice: { target in seen.add(target); return rig.wire.factory(target) },
                                     clock: rig.clock.reader)
        _ = await exchange.status(id: "lamp")
        let target = try XCTUnwrap(seen.all.first)
        XCTAssertEqual([target.id, target.ip, target.key], ["lamp", oldIP, "0123456789abcdef"])
        XCTAssertEqual(target.version, .v34)
    }

    func testA914ArmsTheSkipAndDoesNotTriggerRecovery() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(914))])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(914)))
        XCTAssertTrue(rig.exchange.shouldSkipLocal("lamp"))
        XCTAssertEqual(rig.arp.reads, 0, "recovery only runs for 901 / 905")
        XCTAssertEqual(rig.wire.callsSnapshot().count, 1)
        rig.clock.advance(301)
        XCTAssertFalse(rig.exchange.shouldSkipLocal("lamp"))
    }

    func testSuccessAfterTheWindowClearsTheSkipHistory() async throws {
        let rig = try rig(devices: [lamp()])
        rig.wire.script(status: oldIP, [.failure(tuyaError(914)), .success(["1": .bool(true)])])
        _ = await rig.exchange.status(id: "lamp")
        rig.clock.advance(301)
        let second = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(second, .ok(["1": .bool(true)]))
        XCTAssertFalse(rig.exchange.shouldSkipLocal("lamp"))
    }

    func testStatusRecoversAMovedDeviceAndPersistsTheNewAddress() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(905))])
        rig.wire.script(status: newIP, [.success(["1": .bool(false)])])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .ok(["1": .bool(false)]))
        XCTAssertEqual(rig.wire.callsSnapshot().map(\.ip), [oldIP, newIP])
        XCTAssertEqual(try rig.roster.entry(id: "lamp")?.ip, newIP)
        XCTAssertFalse(rig.exchange.shouldSkipLocal("lamp"))
    }

    func testRetryFailureReturnsTheRetrysErrorAndRecoversOnlyOnce() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(901))])
        rig.wire.script(status: newIP, [.failure(tuyaError(914))])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(914)))
        XCTAssertEqual(rig.arp.reads, 1)
        XCTAssertEqual(rig.wire.callsSnapshot().count, 2)
        XCTAssertFalse(rig.exchange.shouldSkipLocal("lamp"), "only the first failure is noted, as in the bridge")
    }

    func testAnOverBudgetRetryIsSkippedButTheMoveIsKept() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        let slow = FakeARP([ARPEntry(ip: newIP, mac: mac)])
        let config = Fixture.config(retryBudget: 3)
        let recovery = LANRecovery(config: config.recovery, arp: slow, sweeper: rig.sweeper, roster: rig.roster,
                                   clock: rig.clock.reader)
        // The attempt "took" 4 s: the clock advances inside the failing call.
        let clock = rig.clock
        let exchange = LocalExchange(config: config, roster: rig.roster, recovery: recovery, health: rig.exchange.health,
                                     makeDevice: { target in
                                         clock.advance(4)
                                         return rig.wire.factory(target)
                                     }, clock: clock.reader)
        rig.wire.script(status: oldIP, [.failure(tuyaError(905))])
        let result = await exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(905)))
        XCTAssertEqual(rig.wire.callsSnapshot().count, 1)
        XCTAssertEqual(try rig.roster.entry(id: "lamp")?.ip, newIP, "persisted for the next request")
    }

    func testAMacStillAtTheOldAddressChangesNothing() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: oldIP, mac: mac)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(905))])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(905)))
        XCTAssertEqual(rig.wire.callsSnapshot().count, 1)
        XCTAssertEqual(try rig.roster.entry(id: "lamp")?.ip, oldIP)
        await rig.recovery.waitForSweep()
        XCTAssertTrue(rig.sweeper.targets.isEmpty)
    }

    // MARK: - Set

    func testAnEchoIsTheConfirmationAndCostsNoReadback() async throws {
        let rig = try rig(devices: [lamp()])
        rig.wire.script(set: oldIP, [.success(["1": .bool(true)])])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .ok(LocalSetOutcome(dps: ["1": .bool(true)], confirmed: true)))
        XCTAssertEqual(rig.wire.callsSnapshot().map(\.op), [.set])
    }

    func testNoEchoMeansOneStatusReadback() async throws {
        let rig = try rig(devices: [lamp()])
        rig.wire.script(set: oldIP, [.success(nil)])
        rig.wire.script(status: oldIP, [.success(["1": .bool(true), "2": .int(500)])])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .ok(LocalSetOutcome(dps: ["1": .bool(true), "2": .int(500)], confirmed: true)))
        XCTAssertEqual(rig.wire.callsSnapshot().map(\.op), [.set, .status])
    }

    func testAFailedReadbackIsStillOkButUnconfirmed() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(set: oldIP, [.success(nil)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(901))])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .ok(LocalSetOutcome(dps: nil, confirmed: false)))
        XCTAssertEqual(rig.wire.callsSnapshot().map(\.op), [.set, .status])
        XCTAssertEqual(rig.arp.reads, 0, "a failed readback does not start address recovery")
        XCTAssertEqual(try rig.roster.entry(id: "lamp")?.ip, oldIP)
    }

    func testASetNeverResendsToTheSameAddress() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: oldIP, mac: mac)])
        rig.wire.script(set: oldIP, [.failure(tuyaError(901))])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .failed(tuyaError(901)))
        XCTAssertEqual(rig.wire.callsSnapshot(), [FakeWire.Call(ip: oldIP, id: "lamp", op: .set)])
    }

    func testASetRetriesOnceAtTheNewAddressWhenTheMacMoved() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(set: oldIP, [.failure(tuyaError(901))])
        rig.wire.script(set: newIP, [.success(["1": .bool(true)])])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .ok(LocalSetOutcome(dps: ["1": .bool(true)], confirmed: true)))
        XCTAssertEqual(rig.wire.callsSnapshot().map(\.ip), [oldIP, newIP])
        XCTAssertEqual(try rig.roster.entry(id: "lamp")?.ip, newIP)
    }

    func testASetFailingAtTheNewAddressTooIsReportedAndNotRetriedAgain() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(set: oldIP, [.failure(tuyaError(905))])
        rig.wire.script(set: newIP, [.failure(tuyaError(901))])
        let result = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)])
        XCTAssertEqual(result, .failed(tuyaError(901)))
        XCTAssertEqual(rig.wire.callsSnapshot().count, 2)
    }

    // MARK: - Unknown MAC sweep

    func testAnUnknownMacSchedulesOneBackgroundSweepPerCooldown() async throws {
        let rig = try rig(devices: [lamp()], arp: [ARPEntry(ip: "192.0.2.200", mac: "de:ad:be:ef:00:01")])
        rig.wire.script(status: oldIP, [.failure(tuyaError(905))])
        _ = await rig.exchange.status(id: "lamp")
        await rig.recovery.waitForSweep()
        XCTAssertEqual(rig.sweeper.targets, [oldIP])
        _ = await rig.exchange.status(id: "lamp")
        await rig.recovery.waitForSweep()
        XCTAssertEqual(rig.sweeper.targets.count, 1, "inside the cooldown")
        rig.clock.advance(301)
        _ = await rig.exchange.status(id: "lamp")
        await rig.recovery.waitForSweep()
        XCTAssertEqual(rig.sweeper.targets.count, 2)
    }

    func testAnUnreadableArpTableDoesNothingAndDoesNotSweep() async throws {
        let rig = try rig(devices: [lamp()], arp: [])
        rig.wire.script(status: oldIP, [.failure(tuyaError(901))])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(901)))
        await rig.recovery.waitForSweep()
        XCTAssertTrue(rig.sweeper.targets.isEmpty)
    }

    func testADeviceWithoutAMacIsNeverRecovered() async throws {
        let rig = try rig(devices: [lamp(mac: nil)], arp: [ARPEntry(ip: newIP, mac: mac)])
        rig.wire.script(status: oldIP, [.failure(tuyaError(901))])
        let result = await rig.exchange.status(id: "lamp")
        XCTAssertEqual(result, .failed(tuyaError(901)))
        XCTAssertEqual(rig.arp.reads, 0)
    }

    // MARK: - Concurrency

    func testOneDevicesExchangesNeverOverlap() async throws {
        let rig = try rig(devices: [lamp()])
        rig.wire.holdSeconds = 0.02
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { _ = await rig.exchange.status(id: "lamp") } }
            for _ in 0..<3 { group.addTask { _ = await rig.exchange.set(id: "lamp", dps: ["1": .bool(true)]) } }
        }
        XCTAssertEqual(rig.wire.callsSnapshot().count, 9)
        XCTAssertEqual(rig.wire.maxPerDevice, 1)
    }

    func testTheGlobalCapBoundsExchangesInFlightAcrossDevices() async throws {
        let ids = (0..<12).map { "dev\($0)" }
        let rig = try rig(devices: ids.map { Fixture.device(id: $0, ip: "192.0.2.\(100 + ids.firstIndex(of: $0)!)") },
                          maxConcurrent: 3)
        rig.wire.holdSeconds = 0.03
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { _ = await rig.exchange.status(id: id) } }
        }
        XCTAssertEqual(rig.wire.callsSnapshot().count, 12)
        XCTAssertEqual(rig.wire.maxTotal, 3)
        XCTAssertEqual(rig.wire.maxPerDevice, 1)
    }
}

private final class SeenTargets: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [LocalTarget] = []

    func add(_ target: LocalTarget) { lock.lock(); targets.append(target); lock.unlock() }
    var all: [LocalTarget] { lock.lock(); defer { lock.unlock() }; return targets }
}

private extension TuyaJSON {
    /// The same record with another id.
    func replacingID(_ id: String) -> TuyaJSON {
        guard case .object(var object) = self else { return self }
        object["id"] = .string(id)
        return .object(object)
    }
}

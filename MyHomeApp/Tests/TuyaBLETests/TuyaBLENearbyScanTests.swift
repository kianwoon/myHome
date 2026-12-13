import XCTest
@testable import TuyaBLE

/// The read-only nearby-device list: every Tuya advert stays listed, decoded when possible and
/// always with its raw bytes. Vectors are synthetic (fake uuid, no keys).
final class TuyaBLENearbyScanTests: XCTestCase {
    private let vectors = Vectors.shared
    private let heard = Date(timeIntervalSince1970: 1_000)

    /// Adverts that finish after the last one, and a transport that cannot connect: the scan must only listen.
    private final class ListenOnlyTransport: TuyaBLETransport, @unchecked Sendable {
        let reports: [TuyaBLEAdvertReport]
        init(_ reports: [TuyaBLEAdvertReport]) { self.reports = reports }
        func adverts() -> AsyncStream<TuyaBLEAdvertReport> {
            AsyncStream { continuation in
                for report in reports { continuation.yield(report) }
                continuation.finish()
            }
        }
        func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink {
            XCTFail("the nearby scan must never connect")
            throw TuyaBLEError.timeout("connect")
        }
    }

    private var v3Bound: TuyaBLEAdvertReport { advertReport(id: "p-v3", vectors.dict("adverts")["bound"] as! [String: Any]) }
    private var v3Unbound: TuyaBLEAdvertReport { advertReport(id: "p-v3u", vectors.dict("adverts")["unbound"] as! [String: Any]) }
    private var v4Vectors: [String: Any] { (vectors.json["v4"] as! [String: Any])["adverts"] as! [String: Any] }
    private var v4Bound: TuyaBLEAdvertReport {
        v4AdvertReport(id: "p-v4", v4Vectors["boundV2Enabled"] as! [String: Any])
    }

    private func scan() -> TuyaBLENearbyScan { TuyaBLENearbyScan(now: { [heard] in heard }) }

    func testBoundV3AdvertIsDecodedWithFlagsByte() async {
        let scan = scan()
        await scan.ingest(v3Bound)
        let device = await scan.devices().first
        XCTAssertEqual(device?.kind, "supported")
        XCTAssertEqual(device?.deviceUUID, vectors.string("uuid"))
        XCTAssertEqual(device?.protocolVersion, 3)
        XCTAssertEqual(device?.bound, true)
        XCTAssertNil(device?.securityV2Supported)
        XCTAssertEqual(device?.lastHeard, heard)
        XCTAssertNotNil(device?.flagsText)
        XCTAssertNil(device?.frameControlText)
        XCTAssertNotNil(device?.serviceDataHex["A201"])
        XCTAssertNotNil(device?.manufacturerDataHex)
    }

    func testUnboundV3AdvertReportsNotBound() async {
        let scan = scan()
        await scan.ingest(v3Unbound)
        let device = await scan.devices().first
        XCTAssertEqual(device?.bound, false)
    }

    func testProtocol4AdvertShowsSecurityBitsAndFrameControl() async {
        let scan = scan()
        await scan.ingest(v4Bound)
        let device = await scan.devices().first
        XCTAssertEqual(device?.kind, "protocol4")
        XCTAssertEqual(device?.protocolVersion, 4)
        XCTAssertEqual(device?.bound, true)
        XCTAssertEqual(device?.securityV2Supported, true)
        XCTAssertEqual(device?.securityV2Enabled, true)
        // Frame control 4b 0c: every bit of both bytes is written out.
        XCTAssertEqual(device?.frameControlText, "0x4B 0x0C = 01001011 00001100")
        XCTAssertNil(device?.flagsText)
    }

    func testUnknownTuyaAdvertStaysListedWithRawHex() async {
        let advert = TuyaBLEAdvertisement(serviceData: ["FD50": [0x41, 0x02, 0xEE]], serviceUUIDs: ["FD50"],
                                          manufacturerData: [0xD0, 0x07, 0x01, 0x02], localName: "Fan")
        let scan = scan()
        await scan.ingest(TuyaBLEAdvertReport(peripheralID: "p-odd", rssi: -70, advertisement: advert))
        let device = await scan.devices().first
        XCTAssertEqual(device?.kind, "unsupported(newAdvertLayout)")
        XCTAssertNil(device?.deviceUUID)
        XCTAssertNil(device?.bound)
        XCTAssertEqual(device?.localName, "Fan")
        XCTAssertEqual(device?.serviceDataHex["FD50"], "41 02 EE")
        XCTAssertEqual(device?.manufacturerDataHex, "D0 07 01 02")
        XCTAssertEqual(device?.frameControlText, "0x41 0x02 = 01000001 00000010")
    }

    func testCorruptV3AdvertIsUndecodableButListed() async {
        let advert = TuyaBLEAdvertisement(serviceData: ["A201": [0x00, 0x01]], manufacturerData: [0xD0, 0x07, 0x80, 0x03])
        let scan = scan()
        await scan.ingest(TuyaBLEAdvertReport(peripheralID: "p-bad", rssi: -50, advertisement: advert))
        let device = await scan.devices().first
        XCTAssertEqual(device?.kind, "undecodable(ciphertext)")
        XCTAssertEqual(device?.flagsText, "0x80 = 10000000")
    }

    func testManufacturerOnlyAdvertIsListedAsNotTuya() async {
        let advert = TuyaBLEAdvertisement(manufacturerData: [0xD0, 0x07, 0x00])
        let scan = scan()
        await scan.ingest(TuyaBLEAdvertReport(peripheralID: "p-mfr", rssi: -80, advertisement: advert))
        let device = await scan.devices().first
        XCTAssertEqual(device?.kind, "notTuya")
        XCTAssertEqual(device?.manufacturerDataHex, "D0 07 00")
    }

    func testLatestReportWinsAndListIsSortedBySignal() async {
        let first = v3Bound
        let stronger = TuyaBLEAdvertReport(peripheralID: first.peripheralID, rssi: -30, advertisement: first.advertisement)
        let scan = scan()
        await scan.ingest(first)
        await scan.ingest(v4Bound)
        await scan.ingest(stronger)
        let devices = await scan.devices()
        XCTAssertEqual(devices.map(\.peripheralID), ["p-v3", "p-v4"])
        XCTAssertEqual(devices.first?.rssi, -30)
        await scan.clear()
        let emptied = await scan.devices()
        XCTAssertTrue(emptied.isEmpty)
    }

    func testRunListensToTheTransportAndReportsEachAdvert() async {
        let scan = scan()
        let seen = CountBox()
        await scan.run(transport: ListenOnlyTransport([v3Bound, v4Bound])) { devices in seen.record(devices.count) }
        XCTAssertEqual(seen.counts, [1, 2])
    }

    func testDiagnosticsTextHasDecodedAndRawFields() async {
        let odd = TuyaBLEAdvertisement(serviceData: ["FD50": [0x41, 0x02, 0xEE]], manufacturerData: [0xD0, 0x07, 0x01, 0x02],
                                       localName: "Fan")
        let scan = scan()
        await scan.ingest(v3Bound)
        await scan.ingest(v4Bound)
        await scan.ingest(TuyaBLEAdvertReport(peripheralID: "p-odd", rssi: -90, advertisement: odd))
        let uuid = vectors.string("uuid")
        let text = TuyaBLENearbyReport.diagnosticsText(devices: await scan.devices(), knownNames: [uuid: "Heater"],
                                                       generatedAt: heard)
        XCTAssertTrue(text.contains("devices: 3"))
        XCTAssertTrue(text.contains("generated: 1970-01-01T00:16:40Z"))
        XCTAssertTrue(text.contains("decoded: supported"))
        XCTAssertTrue(text.contains("decoded: protocol4"))
        XCTAssertTrue(text.contains("decoded: unsupported(newAdvertLayout)"))
        XCTAssertTrue(text.contains("device uuid: \(uuid)"))
        XCTAssertTrue(text.contains("on account: yes (Heater)"))
        XCTAssertTrue(text.contains("security v2 enabled: true"))
        XCTAssertTrue(text.contains("v4 frame control: 0x4B 0x0C = 01001011 00001100"))
        XCTAssertTrue(text.contains("service data FD50: 41 02 EE"))
        XCTAssertTrue(text.contains("manufacturer data: D0 07 01 02"))
        XCTAssertTrue(text.contains("name: Fan"))
    }

    func testUnknownUUIDIsMarkedNotOnAccount() async {
        let scan = scan()
        await scan.ingest(v3Unbound)
        let text = TuyaBLENearbyReport.diagnosticsText(devices: await scan.devices(), generatedAt: heard)
        XCTAssertTrue(text.contains("on account: no"))
        XCTAssertTrue(text.contains("bound flag: false"))
    }
}

private final class CountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []
    func record(_ count: Int) { lock.lock(); values.append(count); lock.unlock() }
    var counts: [Int] { lock.lock(); defer { lock.unlock() }; return values }
}

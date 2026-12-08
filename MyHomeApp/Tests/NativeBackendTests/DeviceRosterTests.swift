import Darwin
import Foundation
import TuyaCloud
import XCTest
@testable import NativeBackend

final class DeviceRosterTests: XCTestCase {
    private func goldenCopy() throws -> (DeviceRoster, Data) {
        let directory = Fixture.tempDirectory(self)
        let golden = try Data(contentsOf: Fixture.fixtureURL("devices-golden.json"))
        try golden.write(to: directory.appendingPathComponent("devices.json"))
        return (DeviceRoster(directory: directory, fileName: "devices.json"), golden)
    }

    func testNoOpUpdateReproducesPythonsBytes() throws {
        let (roster, golden) = try goldenCopy()
        try roster.update { _ in }
        XCTAssertEqual(try Data(contentsOf: roster.fileURL), golden)
    }

    func testMergeChangesOneFieldAndKeepsEverythingElseByteForByte() throws {
        let (roster, golden) = try goldenCopy()
        let live = try roster.setIP(id: "bf0123456789abcdef0123", ip: "192.0.2.99")
        XCTAssertEqual(live?.ip, "192.0.2.99")
        let before = String(decoding: golden, as: UTF8.self)
        let after = String(decoding: try Data(contentsOf: roster.fileURL), as: UTF8.self)
        XCTAssertEqual(after, before.replacingOccurrences(of: "192.0.2.10", with: "192.0.2.99"))
    }

    func testMergeAddsNewFieldAtTheEndAndLeavesOtherRecordsAlone() throws {
        let (roster, _) = try goldenCopy()
        try roster.merge(id: "bf0123456789abcdef0124", fields: ["room": .string("Den")])
        let devices = try roster.devices()
        XCTAssertEqual(devices[1].raw.keys.last, "room")
        XCTAssertEqual(devices[1].raw["room"], .string("Den"))
        XCTAssertEqual(devices[0].raw["futureField"]?.objectValue?["nested"]?.arrayValue?.count, 5)
        XCTAssertEqual(devices[0].raw["tiny"], .double(1e-07))
    }

    func testUnknownIdChangesNothing() throws {
        let (roster, golden) = try goldenCopy()
        XCTAssertNil(try roster.setIP(id: "missing", ip: "192.0.2.1"))
        XCTAssertEqual(try Data(contentsOf: roster.fileURL), golden)
    }

    func testWrittenFileIsOwnerOnlyAndNoTempFileIsLeft() throws {
        let (roster, _) = try goldenCopy()
        try roster.setIP(id: "bf0123456789abcdef0123", ip: "192.0.2.50")
        var info = stat()
        XCTAssertEqual(stat(roster.fileURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let names = try FileManager.default.contentsOfDirectory(atPath: roster.fileURL.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["devices.json"])
    }

    func testMissingDirectoryIsCreatedOwnerOnly() throws {
        let parent = Fixture.tempDirectory(self)
        let nested = parent.appendingPathComponent("a/b", isDirectory: true)
        let roster = DeviceRoster(directory: nested, fileName: "devices.json")
        XCTAssertEqual(try roster.devices(), [])
        try roster.update { $0 = [Fixture.device(id: "x")] }
        var info = stat()
        XCTAssertEqual(stat(nested.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(try roster.devices().count, 1)
    }

    func testWrappedDevicesObjectIsReadAndWrittenBackAsAList() throws {
        let directory = Fixture.tempDirectory(self)
        let url = directory.appendingPathComponent("devices.json")
        try Data(#"{"devices": [{"id": "a", "ip": "192.0.2.1"}]}"#.utf8).write(to: url)
        let roster = DeviceRoster(directory: directory, fileName: "devices.json")
        XCTAssertEqual(try roster.devices().first?.id, "a")
        try roster.setIP(id: "a", ip: "192.0.2.2")
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self),
                       "[\n  {\n    \"id\": \"a\",\n    \"ip\": \"192.0.2.2\"\n  }\n]\n")
    }

    func testMalformedFileThrowsAndIsNeverOverwritten() throws {
        let directory = Fixture.tempDirectory(self)
        let url = directory.appendingPathComponent("devices.json")
        try Data("not json".utf8).write(to: url)
        let roster = DeviceRoster(directory: directory, fileName: "devices.json")
        XCTAssertThrowsError(try roster.devices())
        XCTAssertThrowsError(try roster.setIP(id: "a", ip: "192.0.2.2"))
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8))
    }

    func testThrowingMutatorWritesNothing() throws {
        let (roster, golden) = try goldenCopy()
        struct Boom: Error {}
        XCTAssertThrowsError(try roster.update { list in
            list.removeAll()
            throw Boom()
        })
        XCTAssertEqual(try Data(contentsOf: roster.fileURL), golden)
    }

    func testEntryAccessorsTreatEmptyAndNumbersLikePython() throws {
        let (roster, _) = try goldenCopy()
        let fan = try XCTUnwrap(try roster.entry(id: "bf0123456789abcdef0124"))
        XCTAssertNil(fan.ip)
        XCTAssertNil(fan.key)
        XCTAssertEqual(fan.localVersion, .v34)
        let numeric = RosterEntry(TuyaJSONObject([("version", .double(3.5))]))
        XCTAssertEqual(numeric.localVersion, .v35)
        XCTAssertNil(RosterEntry(TuyaJSONObject([("version", .string("3.3"))])).localVersion)
    }

    func testConcurrentWritersOnTwoStoresDropNoUpdate() throws {
        let directory = Fixture.tempDirectory(self)
        let ids = (0..<40).map { "dev\($0)" }
        let seed = DeviceRoster(directory: directory, fileName: "devices.json")
        try seed.update { $0 = ids.map { Fixture.device(id: $0, ip: "192.0.2.1") } }
        let stores = [DeviceRoster(directory: directory, fileName: "devices.json"),
                      DeviceRoster(directory: directory, fileName: "devices.json")]
        DispatchQueue.concurrentPerform(iterations: ids.count * 2) { index in
            let id = ids[index / 2]
            let field = index % 2 == 0 ? "ip" : "room"
            _ = try? stores[index % 2].merge(id: id, fields: [field: .string("w\(index)")])
        }
        for (position, entry) in try seed.devices().enumerated() {
            XCTAssertEqual(entry.id, ids[position])
            XCTAssertEqual(entry.raw["ip"], .string("w\(position * 2)"), ids[position])
            XCTAssertEqual(entry.raw["room"], .string("w\(position * 2 + 1)"), ids[position])
        }
    }

    func testDataDirectoryResolution() {
        let config = Fixture.config().dataDirectory
        let home = URL(fileURLWithPath: "/home/fake", isDirectory: true)
        XCTAssertEqual(DataDirectory.resolve(config, environment: ["MYHOME_DATA_DIR": "/tmp/x"], home: home).path, "/tmp/x")
        XCTAssertEqual(DataDirectory.resolve(config, environment: [:], home: home).path,
                       "/home/fake/Library/Application Support/MyHome")
        XCTAssertEqual(DataDirectory.resolve(config, environment: ["MYHOME_DATA_DIR": ""], home: home).path,
                       "/home/fake/Library/Application Support/MyHome")
    }
}

import Foundation
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// The bridge's defaults, as a host would supply them (bridge.py,
/// lan_recovery.py, local_health.py). Source has no such defaults.
enum Fixture {
    static func config(retryBudget: Double = 3.0, healthCodes: [String] = ["914"],
                       maxConcurrent: Int = 8) -> NativeBackendConfig {
        NativeBackendConfig(
            dataDirectory: DataDirectoryConfig(overrideVariable: "MYHOME_DATA_DIR",
                                               homeRelativeComponents: ["Library", "Application Support", "MyHome"],
                                               rosterFileName: "devices.json"),
            exchange: ExchangeConfig(maxConcurrentExchanges: maxConcurrent),
            local: TuyaLocalConfig(port: 6668, connectTimeoutSeconds: 5, readTimeoutSeconds: 5, maxPayloadBytes: 1440,
                                   emptyReplyRetries: 5, negotiationReadAttempts: 2, sendWaitSeconds: 0.01,
                                   errorTexts: ["901": "Network Error: Unable to Connect",
                                                "905": "Network Error: Device Unreachable",
                                                "914": "Check device key or version"]),
            recovery: LANRecoveryConfig(connectErrors: ["901", "905"], commandLauncher: "/usr/bin/env", arpCommand: ["arp", "-an"],
                                        ifconfigCommand: ["ifconfig"], commandTimeoutSeconds: 5,
                                        retryBudgetSeconds: retryBudget, sweepCooldownSeconds: 300, sweepMaxHosts: 1024,
                                        sweepIntervalSeconds: 0.004, sweepSettleSeconds: 2, sweepPort: 9),
            health: LocalHealthConfig(enabled: true, codes: healthCodes, backoffSeconds: 300, maxBackoffSeconds: 3600),
            discovery: TuyaDiscoveryConfig(ports: [6666, 6667, 7000], windowSeconds: 18, maxDatagramBytes: 4048))
    }

    /// A fresh directory under the system temp dir; removed at test teardown.
    static func tempDirectory(_ test: XCTestCase) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nativebackend-tests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    static func fixtureURL(_ name: String) -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            fatalError("missing fixture " + name)
        }
        return url
    }

    /// A roster record: the fields the exchange reads.
    static func device(id: String, ip: String? = "192.0.2.10", key: String? = "0123456789abcdef",
                       version: String? = "3.5", mac: String? = "aa:bb:cc:00:11:22",
                       codes: [(code: String, dp: String)]? = nil) -> TuyaJSON {
        var pairs: [(String, TuyaJSON)] = [("id", .string(id)), ("name", .string("Device " + id))]
        if let codes = codes { pairs.append(("codes", .object(TuyaJSONObject(codes.map { ($0.code, .string($0.dp)) })))) }
        if let ip = ip { pairs.append(("ip", .string(ip))) }
        if let key = key { pairs.append(("key", .string(key))) }
        if let version = version { pairs.append(("version", .string(version))) }
        if let mac = mac { pairs.append(("mac", .string(mac))) }
        return .object(TuyaJSONObject(pairs))
    }

    static func roster(_ test: XCTestCase, devices: [TuyaJSON]) throws -> DeviceRoster {
        let roster = DeviceRoster(directory: tempDirectory(test), fileName: "devices.json")
        try roster.update { $0 = devices }
        return roster
    }
}

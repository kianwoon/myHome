import Foundation
import TuyaCloud
import TuyaLocal
import XCTest
@testable import NativeBackend

/// Canned Tuya IoT Core replies (fake ids only), in the envelope the API uses.
enum IoTReply {
    /// A server-side failure body (quota exhausted): `success: false`, never a token problem.
    static let failure = #"{"success": false, "msg": "quota exceeded", "code": 28841004}"#

    static func ok(_ result: String) -> String { #"{"success": true, "result": \#(result)}"# }
}

/// The three account states that decide which cloud path answers first
/// (bridge.py `_remote_call`). The App API fake answers whenever it is asked, so
/// each test reads the call logs of both fakes to see the order.
extension BridgeRig {
    /// A roster device that has a code map and a product id, like a synced one.
    static func lamp(_ id: String = "dev1") -> TuyaJSON {
        guard case .object(let object) = Fixture.device(id: id, codes: [("switch_1", "1")]) else { return .null }
        return .object(object.setting("product_id", .string("p1")))
    }

    /// An App API account with NO session: IoT Core is asked first, the App API second.
    static func iotFirst(_ test: XCTestCase, devices: [TuyaJSON] = [lamp()]) throws -> BridgeRig {
        let rig = try BridgeRig(test)
        try rig.seedRoster(devices)
        try rig.writeCredentials(account())
        return rig
    }

    /// An App API account with a live session: the App API is asked first.
    static func appFirst(_ test: XCTestCase, devices: [TuyaJSON] = [lamp()]) throws -> BridgeRig {
        let rig = try iotFirst(test, devices: devices)
        try rig.writeSession(["email": "user@example.com", "countryCode": "44", "sid": "sid-1", "at": "a", "savedAt": 1])
        return rig
    }

    /// IoT Core credentials and no App API account: only IoT Core can answer.
    static func iotOnly(_ test: XCTestCase, devices: [TuyaJSON] = [lamp()]) throws -> BridgeRig {
        let rig = try BridgeRig(test)
        try rig.seedRoster(devices)
        try rig.writeCredentials(iotKeys)
        return rig
    }

    /// A status read the local exchange fails, so the cloud has to answer.
    func failLocalStatus() {
        wire.script(status: "192.0.2.10", [.failure(.init(code: 905, message: "Network Error: Device Unreachable"))])
    }

    func failLocalSet() {
        wire.script(set: "192.0.2.10", [.failure(.init(code: 901, message: "Network Error: Unable to Connect"))])
    }
}

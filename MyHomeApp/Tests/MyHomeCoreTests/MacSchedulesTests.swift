import HomeSchedules
import XCTest
@testable import MyHomeCore

/// Records every command; `schedules` answers with one stored "Open" timer.
private final class ScheduleBridge: BridgeSending, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String: Any]] = []
    private var refusal: String?
    func refuse(_ reason: String) { lock.withLock { refusal = reason } }
    func sent(_ command: String) -> [[String: Any]] {
        lock.withLock { log.filter { $0["cmd"] as? String == command } }
    }
    func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let refusal = lock.withLock { log.append(payload); return self.refusal }
        if let refusal { return ["ok": false, "error": refusal] }
        guard payload["cmd"] as? String == "schedules" else { return ["ok": true] }
        return ["ok": true, "schedules": [Self.open]]
    }
    static let open: [String: Any] = [
        "category": "schedule", "group_id": "42", "alias_name": "Morning", "time": "08:00", "loops": "1111111",
        "code": "control", "value": false, "status": 1, "ours": true, "action": "Open"
    ]
}

@MainActor
final class MacSchedulesTests: XCTestCase {
    private func make() -> (MacSchedules, ScheduleBridge, Device, DeviceStore) {
        let bridge = ScheduleBridge()
        let defaults = UserDefaults(suiteName: "MacSchedulesTests-\(UUID())")!
        let store = DeviceStore(bridge: bridge, defaults: defaults)
        let device = Device(id: "curtain0", name: "Curtain", ip: "192.168.1.10", version: "3.3",
                            category: "cl", group: nil, online: true)
        store.bridgeRoster = [device]
        store.rebuildBriturnRoster()
        return (MacSchedules(store: store, layout: HomeLayout(groupedLightCategories: ["dj"], speakerCategories: ["speaker"]), readsAtOnce: 2, file: nil), bridge, device, store)
    }

    private func readOpen(_ schedules: MacSchedules, _ device: Device) async throws -> DeviceSchedule {
        await schedules.center.refresh(memberIDs: [device.id])
        return try XCTUnwrap(schedules.tuya[device.id]?.first)
    }

    func testAnOpenTimerIsNeitherOnNorOff() async throws {
        let (schedules, _, device, store) = make()
        let open = try await readOpen(schedules, device)
        let slot = try XCTUnwrap(ScheduleSlot(tuya: open))
        XCTAssertNil(slot.action.isOn)
        XCTAssertEqual(slot.action.text, "Open")
        withExtendedLifetime(store) {}
    }

    /// Changing only the time of an "Open" timer must not send an action, which would store "Close".
    func testEditingTheTimeSendsNoAction() async throws {
        let (schedules, bridge, device, store) = make()
        let open = try await readOpen(schedules, device)
        let days = Array(repeating: true, count: 7)
        let done = await schedules.edit(open, of: device, with: .init(name: "Morning", days: days, time: "09:15", on: nil))
        XCTAssertTrue(done)
        let edit = try XCTUnwrap(bridge.sent("schededit").first)
        XCTAssertNil(edit["on"])
        XCTAssertEqual(edit["time"] as? String, "09:15")
        XCTAssertEqual(edit["category"] as? String, "schedule")
        XCTAssertEqual(edit["group_id"] as? String, "42")
        withExtendedLifetime(store) {}
    }

    func testDeleteAndSwitchNameTheStoredTimer() async throws {
        let (schedules, bridge, device, store) = make()
        let open = try await readOpen(schedules, device)
        await schedules.setEnabled(open, of: device, false)
        await schedules.remove(open, of: device)
        XCTAssertEqual(bridge.sent("schedtoggle").first?["enable"] as? Bool, false)
        XCTAssertEqual(bridge.sent("scheddel").first?["group_id"] as? String, "42")
        withExtendedLifetime(store) {}
    }

    func testARefusalIsReported() async throws {
        let (schedules, bridge, device, store) = make()
        let open = try await readOpen(schedules, device)
        bridge.refuse("permission denied")
        let done = await schedules.removeSchedule(open.id, memberID: device.id)
        XCTAssertFalse(done)
        XCTAssertEqual(schedules.errors[device.id], "permission denied")
        withExtendedLifetime(store) {}
    }
}

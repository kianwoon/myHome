import XCTest
@testable import MyHomeCore

final class DeviceTitlesTests: XCTestCase {
    private func light(_ mac: String, _ name: String, group: String? = nil) -> Device {
        Device(id: "briturn-\(mac)", name: name, ip: "", version: nil, category: "briturn", group: group, online: true)
    }

    func testUniqueNamesAreUntouched() {
        let titles = DeviceTitles.make([light("a1b2c3d4e5f1", "Kitchen"), light("a1b2c3d4e5f2", "Hall", group: "Back")])
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"], DeviceTitles.Title(text: "Kitchen", fromGroup: false))
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "Hall")
    }

    func testDuplicateNamesUseTheirGroupNumberedWithinTheGroup() {
        let devices = [
            light("a1b2c3d4e5f1", "study room", group: "study room Back"),
            light("a1b2c3d4e5f2", "Study Room ", group: "study room Back"),
            light("a1b2c3d4e5f3", "study room", group: "study room Front"),
            light("a1b2c3d4e5f4", "study room", group: "study room Front"),
        ]
        let titles = DeviceTitles.make(devices)
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"], DeviceTitles.Title(text: "study room Back · 1", fromGroup: true))
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "study room Back · 2")
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f3"]?.text, "study room Front · 1")
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f4"]?.text, "study room Front · 2")
    }

    func testLoneGroupedDuplicateIsJustTheGroup() {
        let titles = DeviceTitles.make([light("a1b2c3d4e5f1", "master room", group: "master back"),
                                        light("a1b2c3d4e5f2", "master room")])
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"], DeviceTitles.Title(text: "master back", fromGroup: true))
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "master room · 2")
    }

    func testUngroupedDuplicatesGetShortestUniqueIdSuffix() {
        let titles = DeviceTitles.make([light("a1b2c3d4e5f1", "lamp"), light("a1b2c3d4e5f2", "lamp"),
                                        light("a1b2c3d4e5a2", "lamp")])
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"], DeviceTitles.Title(text: "lamp · 1", fromGroup: false))
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "lamp · F2")
        XCTAssertEqual(titles["briturn-a1b2c3d4e5a2"]?.text, "lamp · A2")
    }

    func testGroupEqualToNameFallsBackToIdSuffix() {
        let titles = DeviceTitles.make([light("a1b2c3d4e5f1", "study room", group: " Study Room"),
                                        light("a1b2c3d4e5f2", "study room", group: "study room")])
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"], DeviceTitles.Title(text: "study room · 1", fromGroup: false))
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "study room · 2")
    }

    func testLeftoverCollisionGetsIdSuffix() {
        // The group title "Hall" collides with another device's unique name "hall".
        let titles = DeviceTitles.make([light("a1b2c3d4e5f1", "lamp", group: "Hall"), light("a1b2c3d4e5f2", "lamp"),
                                        light("a1b2c3d4e5f3", "hall")])
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f1"]?.text, "Hall · 1")
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f3"]?.text, "hall · 3")
        XCTAssertEqual(titles["briturn-a1b2c3d4e5f2"]?.text, "lamp · 2")
    }
}

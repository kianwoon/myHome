import XCTest
@testable import MyHomeCore

final class PageSummaryTests: XCTestCase {
    private let dictionary: [String: Any] = [
        "rooms.allOff": "All off", "rooms.status.on": "%d on", "rooms.status.allOpen": "All open",
        "rooms.status.allClosed": "All closed", "rooms.status.open": "%d open",
        "rooms.status.closed": "%d closed", "rooms.status.offline": "%d offline",
        "rooms.status.join": "%1$@, %2$@", "tile.offline": "Offline",
        "tile.offlineOf": "%1$d of %2$d offline", "mac.section.onOf": "%d of %d on",
        "mac.section.join": " · ",
    ]

    private var phrases: PageSummaryPhrases { PageSummaryPhrases(dictionary: dictionary)! }

    func testStudyRoomOnOpenAndOffline() {
        XCTAssertEqual(phrases.summary(on: 4, switchable: 6, open: 2, closed: 0, offline: 3),
                       "4 on, All open, 3 offline")
    }

    func testCurtainsPageOpenAndClosed() {
        XCTAssertEqual(phrases.summary(on: 0, switchable: 0, open: 3, closed: 1, offline: 0),
                       "3 open, 1 closed")
    }

    func testAllClosedAndUnreadPosition() {
        XCTAssertEqual(phrases.summary(on: 0, switchable: 0, open: 0, closed: 2, offline: 0), "All closed")
        XCTAssertEqual(phrases.summary(on: 0, switchable: 0, open: 1, closed: 0, offline: 0), "All open")
    }

    func testNothingOnIsAllOff() {
        XCTAssertEqual(phrases.summary(on: 0, switchable: 3, open: 0, closed: 0, offline: 0), "All off")
        XCTAssertEqual(phrases.summary(on: 0, switchable: 0, open: 0, closed: 0, offline: 0), "All off")
    }

    func testOfflineOnly() {
        XCTAssertEqual(phrases.summary(on: 0, switchable: 0, open: 0, closed: 0, offline: 2), "All off, 2 offline")
        XCTAssertEqual(phrases.summary(on: 0, switchable: 2, open: 0, closed: 0, offline: 1), "All off, 1 offline")
    }

    func testSectionDetailExamples() {
        XCTAssertEqual(phrases.sectionDetail(on: 0, switchableCount: 3, open: 0, closed: 0, offline: 0, watts: nil),
                       "0 of 3 on")
        XCTAssertEqual(phrases.sectionDetail(on: 3, switchableCount: 6, open: 0, closed: 0, offline: 0, watts: "208.3 W"),
                       "3 of 6 on · 208.3 W")
        XCTAssertEqual(phrases.sectionDetail(on: 1, switchableCount: 1, open: 2, closed: 0, offline: 0, watts: nil),
                       "1 of 1 on · All open")
    }

    func testSectionDetailMixedCurtainsOfflineAndWatts() {
        XCTAssertEqual(phrases.sectionDetail(on: 1, switchableCount: 2, open: 1, closed: 1, offline: 2, watts: "5.0 W"),
                       "1 of 2 on · 1 open, 1 closed · 2 offline · 5.0 W")
    }

    func testGroupOfflineLine() {
        XCTAssertNil(phrases.groupOfflineText(offline: 0, of: 2))
        XCTAssertEqual(phrases.groupOfflineText(offline: 1, of: 2), "1 of 2 offline")
        XCTAssertEqual(phrases.groupOfflineText(offline: 1, of: 1), "Offline")
        XCTAssertEqual(phrases.deviceOfflineText, "Offline")
    }

    func testMissingKeyIsNil() {
        var partial = dictionary
        partial.removeValue(forKey: "tile.offline")
        XCTAssertNil(PageSummaryPhrases(dictionary: partial))
    }

    func testRealMacThemePlistHasEveryKey() throws {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MacTheme.plist")
        let parsed = try XCTUnwrap(PageSummaryPhrases(plist: Data(contentsOf: plist)))
        for key in PageSummaryPhrases.Key.all {
            XCTAssertFalse(parsed.phrases[key, default: ""].isEmpty, key)
        }
        XCTAssertEqual(parsed.summary(on: 4, switchable: 6, open: 2, closed: 0, offline: 3),
                       "4 on, All open, 3 offline")
    }
}

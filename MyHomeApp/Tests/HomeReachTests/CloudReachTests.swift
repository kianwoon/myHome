import HomeReach
import XCTest

final class CloudReachTests: XCTestCase {
    func testFirstMissIsRetriedQuietly() {
        var reach = CloudReach()
        XCTAssertFalse(reach.retryDue)
        reach.missed("TIMEOUT")
        XCTAssertTrue(reach.retryDue)
        XCTAssertFalse(reach.isOut)
        XCTAssertEqual(reach.lastMiss, "TIMEOUT")
    }

    func testSecondMissIsShownAndNotRetriedAgain() {
        var reach = CloudReach()
        reach.missed("TIMEOUT")
        for _ in 0..<3 {
            reach.missed("TIMEOUT")
            XCTAssertFalse(reach.retryDue)
            XCTAssertTrue(reach.isOut)
        }
    }

    func testAnAnswerClearsItAndTheNextOutageIsRetriedAgain() {
        var reach = CloudReach()
        reach.missed("TIMEOUT")
        reach.missed("CONNECT_ERROR")
        reach.answered()
        XCTAssertEqual(reach, CloudReach())
        XCTAssertNil(reach.lastMiss)
        reach.missed("TIMEOUT")
        XCTAssertTrue(reach.retryDue)
        XCTAssertFalse(reach.isOut)
    }
}

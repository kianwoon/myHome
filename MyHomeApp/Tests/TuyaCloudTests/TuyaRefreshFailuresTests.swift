import XCTest
@testable import TuyaCloud

final class TuyaRefreshFailuresTests: XCTestCase {
    private struct Other: Error {}
    private let expired = TuyaCloudError.session("USER_SESSION_INVALID")
    private let timeout = TuyaCloudError(code: "TIMEOUT", number: TuyaErrorNumber.timeout)
    private let refusal = TuyaCloudError(code: "SOME_CODE")

    private func failures(_ errors: Error...) -> TuyaRefreshFailures {
        var result = TuyaRefreshFailures()
        for error in errors { result.add(error) }
        return result
    }

    func testAnExpiredSessionIsNotHiddenByALaterTimeout() {
        XCTAssertTrue(failures(expired, timeout).sessionExpired)
        XCTAssertTrue(failures(timeout, expired).sessionExpired)
    }

    func testATimeoutAndARefusalAreBothKeptInEitherOrder() {
        for result in [failures(timeout, refusal), failures(refusal, timeout)] {
            XCTAssertEqual(result.unreached, timeout)
            XCTAssertEqual(result.refused as? TuyaCloudError, refusal)
            XCTAssertFalse(result.sessionExpired)
        }
    }

    func testAnUnknownErrorIsARefusalAndNoErrorIsNothing() {
        XCTAssertTrue(failures(Other()).refused is Other)
        let none = failures()
        XCTAssertFalse(none.sessionExpired)
        XCTAssertNil(none.unreached)
        XCTAssertNil(none.refused)
    }
}

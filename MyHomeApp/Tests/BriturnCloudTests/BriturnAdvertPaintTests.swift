import XCTest
@testable import BriturnCloud

final class BriturnAdvertPaintTests: XCTestCase {
    private let lit = BriturnState(on: true, rawPower: 0x23, mode: 0, r: 0, g: 0, b: 0, w: 200)
    private let dark = BriturnState(on: false, rawPower: 0x24, mode: 0, r: 0, g: 0, b: 0, w: 200)

    private func paints(_ advert: BriturnState, shown: Bool?, reading: BriturnState?, viaBLE: Bool,
                        online: Bool = true, silent: Bool = false, fresh: Bool = true) -> Bool {
        BriturnAdvertPaint.shouldPaint(advert: advert, shown: shown, reading: reading,
                                       readingViaBLE: viaBLE, cloudOnline: online, cloudSilent: silent,
                                       heardSinceCommand: fresh)
    }

    /// The light did switch off, but the only advert held is from before the command: it must
    /// not paint the light back on.
    func testAdvertFromBeforeTheCommandDoesNotUndoIt() {
        XCTAssertFalse(paints(lit, shown: false, reading: lit, viaBLE: true, fresh: false))
        XCTAssertFalse(paints(lit, shown: false, reading: lit, viaBLE: false, fresh: false))
    }

    /// Group off missed one light: the row was shown off before any read-back while its last
    /// advert said on. The same "on" advert must repaint it (it used to be skipped as a repeat).
    func testRepeatAdvertRepaintsAnUnconfirmedOff() {
        XCTAssertTrue(paints(lit, shown: false, reading: lit, viaBLE: true))
    }

    /// Same miss on a cloud-read light the cloud lists online: walking near must still fix it.
    func testAdvertOverridesUnconfirmedValueOverCloudReading() {
        XCTAssertTrue(paints(lit, shown: false, reading: lit, viaBLE: false))
    }

    func testAdvertRepaintsAfterAFailedSendClearedThePower() {
        XCTAssertTrue(paints(lit, shown: nil, reading: lit, viaBLE: true))
    }

    func testRepeatAdvertMatchingTheShownStateIsSkipped() {
        XCTAssertFalse(paints(lit, shown: true, reading: lit, viaBLE: true))
    }

    func testConfirmedCloudReadingOfOnlineLightWins() {
        XCTAssertFalse(paints(dark, shown: true, reading: lit, viaBLE: false))
    }

    func testChangedAdvertRepaints() {
        XCTAssertTrue(paints(dark, shown: true, reading: lit, viaBLE: true))
    }

    func testFirstAdvertPaints() {
        XCTAssertTrue(paints(lit, shown: nil, reading: nil, viaBLE: false))
    }

    func testOfflineOrSilentCloudLetsAdvertPaint() {
        XCTAssertTrue(paints(dark, shown: true, reading: lit, viaBLE: false, online: false))
        XCTAssertTrue(paints(dark, shown: true, reading: lit, viaBLE: false, silent: true))
    }
}

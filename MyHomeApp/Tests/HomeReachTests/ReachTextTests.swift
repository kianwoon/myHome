import XCTest
@testable import HomeReach

final class ReachTextTests: XCTestCase {
    private let settings = fixtureSettings()
    private let now = at(16, 12, 18, 15)
    private let presenter = ReachPresenter(locale: fixtureLocale, calendar: fixtureCalendar)

    func testKeyResolvesToTheCatalogText() {
        XCTAssertEqual(ReachText(.checking).string, "Checking…")
        XCTAssertEqual(ReachText(.countUnknown, [.number(3)]).string(locale: fixtureLocale), "3 unknown")
        XCTAssertEqual(ReachText(.wasValue, [.text("on"), .text("3 days ago")]).string, "Was on · 3 days ago")
        XCTAssertEqual(ReachText(.tapResultSentNotConfirmed).string, "Sent · not confirmed")
        XCTAssertEqual(ReachText(.trying).string, "Trying…")
    }

    /// The catalog file is read straight from the source tree: an Xcode-built bundle holds it compiled.
    func testEveryKeyExistsInTheCatalogAndTheCatalogHasNoStrays() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HomeReach/Resources/Localizable.xcstrings")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])
        XCTAssertEqual(Set(strings.keys), Set(ReachKey.allCases.map(\.rawValue)))
        for key in ReachKey.allCases {
            XCTAssertNotEqual(ReachCatalog.format(for: key), key.rawValue, "\(key.rawValue) resolves through the bundle")
        }
    }

    func testDesignWordingTable() {
        let expected: [ReachKey: String] = [
            .checking: "Checking…", .notResponding: "Not responding", .unknown: "Unknown",
            .tileNoResponse: "No response", .bluetoothDevice: "Bluetooth device · works when you're nearby",
            .tryCloser: "Move closer: Bluetooth reaches about one room.",
            .tryRejoin: "After Connect to Wi‑Fi it can take a few minutes to come online.",
            .tryUsePhone: "Take your iPhone next to it and use Connect to Wi‑Fi on its page.",
            .turnOn: "Turn on", .turnOff: "Turn off"]
        for (key, text) in expected { XCTAssertEqual(ReachText(key).string, text, key.rawValue) }
        XCTAssertEqual(ReachText(.lastReport, [.text("25 Feb")]).string, "Last report 25 Feb")
        XCTAssertEqual(ReachText(.tileQuiet, [.text("25 Feb")]).string, "Quiet · 25 Feb")
        XCTAssertEqual(ReachText(.connected, [.text("home Wi‑Fi")]).string, "Connected · home Wi‑Fi")
        XCTAssertEqual(ReachText(.factWifi, [.text("x")]).string, "Home Wi‑Fi: x")
        XCTAssertEqual(ReachText(.factCloud, [.text("x")]).string, "Cloud: x")
        XCTAssertEqual(ReachText(.factBluetooth, [.text("x")]).string, "Bluetooth: x")
        XCTAssertEqual(ReachText(.tapResultFailed, [.text("cloud and Bluetooth")]).string, "Didn't respond · tried cloud and Bluetooth")
    }

    // MARK: - Presentation

    func testTileStatusLines() {
        let quiet = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(25, 2, 12, 0))
        XCTAssertEqual(presenter.tileStatus(quiet, now: now, settings: settings).string, "Quiet · 25 Feb")
        let silent = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(13, 12, 20, 3))
        XCTAssertEqual(presenter.tileStatus(silent, now: now, settings: settings).string, "No response")
        XCTAssertEqual(presenter.tileStatus(ReachFacts(hasLANPath: false), now: now, settings: settings).string, "Checking…")
        let live = ReachFacts(hasLANPath: false, cloudOnline: true, cloudLastReport: now, cloudKeptPower: false)
        XCTAssertEqual(presenter.tileStatus(live, now: now, settings: settings).string, "Off")
        let nearby = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(13, 12, 20, 12),
                                bluetoothHeardAt: now, cloudKeptPower: true)
        XCTAssertEqual(presenter.tileStatus(nearby, now: now, settings: settings).string, "Was on · at last report 13 Dec")
        let unknown = ReachFacts(hasLANPath: false, cloudOnline: false, bluetoothHeardAt: now)
        XCTAssertEqual(presenter.tileStatus(unknown, now: now, settings: settings).string, "Unknown")
    }

    func testWasFromOurOwnReadShowsItsAge() {
        let facts = ReachFacts(hasLANPath: false, cloudOnline: false, bluetoothHeardAt: now,
                               ourRead: OurRead(power: false, at: now.addingTimeInterval(-12 * 60 - 600), via: .bluetooth))
        // 22 minutes old: past the 10 minute fresh window.
        XCTAssertEqual(presenter.tileStatus(facts, now: now, settings: settings).string, "Was off · 22 minutes ago")
    }

    func testPageStatusAndFactLines() {
        let heater = ReachFacts(hasLANPath: true, cloudOnline: false, cloudLastReport: at(13, 12, 20, 3))
        XCTAssertEqual(presenter.pageStatus(heater, now: now, settings: settings).string, "Not responding")
        let lines = presenter.factLines(heater, now: now).map { $0.string(locale: fixtureLocale) }
        XCTAssertEqual(lines.count, 1, "no LAN answer and no advert: only the cloud fact")
        XCTAssertTrue(lines[0].hasPrefix("Cloud: offline · last report "), lines[0])
        XCTAssertTrue(lines[0].contains("20:03") && lines[0].contains("13 Dec"), lines[0])

        let master = ReachFacts(hasLANPath: true, lanAnsweredAt: now.addingTimeInterval(-30), cloudOnline: true)
        XCTAssertEqual(presenter.pageStatus(master, now: now, settings: settings).string, "Connected · home Wi‑Fi")
        let masterLines = presenter.factLines(master, now: now).map { $0.string(locale: fixtureLocale) }
        XCTAssertEqual(masterLines, ["Home Wi‑Fi: answered 18:14", "Cloud: online"])

        let kitchen = ReachFacts(hasLANPath: false, bluetoothHeardAt: now.addingTimeInterval(-120), bluetoothOnly: true)
        let kitchenLines = presenter.factLines(kitchen, now: now).map { $0.string(locale: fixtureLocale) }
        XCTAssertEqual(kitchenLines, ["Bluetooth device · works when you're nearby", "Bluetooth: heard 2 minutes ago"])

        let quiet = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(25, 2, 12, 0))
        XCTAssertEqual(presenter.pageStatus(quiet, now: now, settings: settings).string, "Last report 25 Feb")
    }

    func testTapResultLines() {
        XCTAssertNil(presenter.tapResult(.done))
        XCTAssertEqual(presenter.tapResult(.sentNotConfirmed(via: .bluetooth))?.string, "Sent · not confirmed")
        XCTAssertEqual(presenter.tapResult(.didNotRespond(tried: [.cloud, .bluetooth]))?.string,
                       "Didn't respond · tried cloud and Bluetooth")
        XCTAssertEqual(presenter.tapResult(.didNotRespond(tried: [.lan, .cloud, .bluetooth]))?.string,
                       "Didn't respond · tried home Wi‑Fi, cloud and Bluetooth")
    }

    func testUnknownCount() {
        XCTAssertNil(presenter.unknownCount(0))
        XCTAssertEqual(presenter.unknownCount(1)?.string(locale: fixtureLocale), "1 unknown")
    }
}

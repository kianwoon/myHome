import XCTest
@testable import HomeReach

/// The design's section 7 table, "Against the real home (2026-12-16 18:15)", plus the rules around it.
final class ReachStateTests: XCTestCase {
    private let settings = fixtureSettings()
    private let now = at(16, 12, 18, 15)

    private enum Viewer: CaseIterable { case mac, phoneNear, phoneAway }

    private struct Row {
        let name: String
        let facts: (Viewer, Date) -> ReachFacts
        let state: [Viewer: ReachState]
        let connectToWifi: [Viewer: Bool]
    }

    private func phone(_ viewer: Viewer) -> Bool { viewer != .mac }
    private func heard(_ viewer: Viewer, _ now: Date) -> Date? { viewer == .phoneNear ? now.addingTimeInterval(-20) : nil }

    private var rows: [Row] {
        [
            // Heater: cloud offline, last report 20:03 13 Dec. Near, the phone just read "Off" over Bluetooth
            // (the page-open read, R7), so the value is live there.
            Row(name: "Heater",
                facts: { v, now in
                    ReachFacts(hasLANPath: v == .mac, cloudOnline: false, cloudLastReport: at(13, 12, 20, 3),
                               bluetoothHeardAt: self.heard(v, now),
                               ourRead: v == .phoneNear ? OurRead(power: false, at: now.addingTimeInterval(-60), via: .bluetooth) : nil)
                },
                state: [.mac: .notResponding, .phoneNear: .nearby, .phoneAway: .notResponding],
                connectToWifi: [.mac: false, .phoneNear: true, .phoneAway: false]),
            // Dining Fan: cloud offline, last report 20:12 13 Dec, the cloud kept "on"; it reads nothing over Bluetooth.
            Row(name: "Dining Fan",
                facts: { v, now in
                    ReachFacts(hasLANPath: v == .mac, cloudOnline: false, cloudLastReport: at(13, 12, 20, 12),
                               bluetoothHeardAt: self.heard(v, now),
                               ourRead: v == .phoneNear ? OurRead(power: nil, at: now.addingTimeInterval(-60), via: .bluetooth) : nil,
                               cloudKeptPower: true)
                },
                state: [.mac: .notResponding, .phoneNear: .nearby, .phoneAway: .notResponding],
                connectToWifi: [.mac: false, .phoneNear: true, .phoneAway: false]),
            // Master fan: back online 17:45, LAN 192.168.4.40.
            Row(name: "Master fan",
                facts: { v, now in
                    ReachFacts(hasLANPath: v == .mac, lanAnsweredAt: v == .mac ? now.addingTimeInterval(-30) : nil,
                               cloudOnline: true, cloudLastReport: at(16, 12, 17, 45), bluetoothHeardAt: self.heard(v, now),
                               cloudKeptPower: false)
                },
                state: [.mac: .readyLAN, .phoneNear: .readyCloud, .phoneAway: .readyCloud],
                connectToWifi: [.mac: false, .phoneNear: false, .phoneAway: false]),
            // Kitchen Fan: Bluetooth-only, never on Wi-Fi (it can still be joined).
            Row(name: "Kitchen Fan",
                facts: { v, now in
                    ReachFacts(hasLANPath: v == .mac, bluetoothHeardAt: self.heard(v, now), bluetoothOnly: true)
                },
                state: [.mac: .notResponding, .phoneNear: .nearby, .phoneAway: .notResponding],
                connectToWifi: [.mac: false, .phoneNear: true, .phoneAway: false]),
            // Air filter: cloud offline, last report 25 Feb.
            Row(name: "Air filter",
                facts: { v, _ in
                    ReachFacts(hasLANPath: v == .mac, cloudOnline: false, cloudLastReport: at(25, 2, 12, 0))
                },
                state: [.mac: .goneQuiet, .phoneNear: .goneQuiet, .phoneAway: .goneQuiet],
                connectToWifi: [.mac: false, .phoneNear: false, .phoneAway: false]),
            // Living Fan: online, LAN.
            Row(name: "Living Fan",
                facts: { v, now in
                    ReachFacts(hasLANPath: v == .mac, lanAnsweredAt: v == .mac ? now.addingTimeInterval(-10) : nil,
                               cloudOnline: true, cloudLastReport: now.addingTimeInterval(-5), cloudKeptPower: true)
                },
                state: [.mac: .readyLAN, .phoneNear: .readyCloud, .phoneAway: .readyCloud],
                connectToWifi: [.mac: false, .phoneNear: false, .phoneAway: false])
        ]
    }

    func testSectionSevenTable() {
        for row in rows {
            for viewer in Viewer.allCases {
                let facts = row.facts(viewer, now)
                let got = state(facts, now: now, settings: settings)
                XCTAssertEqual(got, row.state[viewer], "\(row.name) / \(viewer)")
                XCTAssertEqual(facts.offersConnectToWifi(state: got), row.connectToWifi[viewer], "\(row.name) connect / \(viewer)")
            }
        }
    }

    func testHeaterNearReadsOffOverBluetoothAndAwayHasButtons() {
        let near = rows[0].facts(.phoneNear, now)
        XCTAssertEqual(powerKnowledge(near, now: now, settings: settings), .live(false, via: .bluetooth))
        XCTAssertEqual(powerKnowledge(near, now: now, settings: settings).controlStyle, .toggle)
        for viewer in [Viewer.mac, .phoneAway] {
            let power = powerKnowledge(rows[0].facts(viewer, now), now: now, settings: settings)
            XCTAssertEqual(power, .unknown, "\(viewer)")
            XCTAssertEqual(power.controlStyle, .onOffButtons)
            XCTAssertEqual(power.tileTapAction, .openDetails, "R4: a tile tap never toggles an unconfirmed device")
        }
    }

    func testDiningFanKeptOnIsAWasEverywhereAndNeverCounted() {
        let reported = at(13, 12, 20, 12)
        for viewer in Viewer.allCases {
            let facts = rows[1].facts(viewer, now)
            let power = powerKnowledge(facts, now: now, settings: settings)
            XCTAssertEqual(power, .was(true, at: reported, source: .lastReport), "\(viewer)")
            XCTAssertFalse(power.isLive)
            XCTAssertFalse(power.countsAsOn, "a stale cloud ON is never counted on (the Dining Fan bug)")
            XCTAssertTrue(power.countsAsUnknown)
            XCTAssertEqual(power.controlStyle, .onOffButtons)
            XCTAssertEqual(power.tileTapAction, .openDetails)
        }
    }

    func testLiveCloudValueIsLiveOnlyWhileReady() {
        var facts = ReachFacts(hasLANPath: false, cloudOnline: true, cloudLastReport: now, cloudKeptPower: true)
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .live(true, via: .cloud))
        XCTAssertTrue(powerKnowledge(facts, now: now, settings: settings).countsAsOn)
        facts.probing = true
        XCTAssertEqual(state(facts, now: now, settings: settings), .checking)
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .live(true, via: .cloud), "a probe does not hide a live value")
        facts.probing = false
        facts.cloudOnline = false
        XCTAssertFalse(powerKnowledge(facts, now: now, settings: settings).isLive, "the cloud went offline: the kept value is stale")
    }

    func testOurOwnReadBeatsTheCloudsKeptValue() {
        let facts = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(13, 12, 20, 12),
                               bluetoothHeardAt: now, ourRead: OurRead(power: false, at: now.addingTimeInterval(-30), via: .bluetooth),
                               cloudKeptPower: true)
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .live(false, via: .bluetooth))
        // Once the read is no longer fresh it is a "was" from our own read, and still newer than the cloud's.
        let later = now.addingTimeInterval(settings.bluetoothValueFreshSeconds + 1)
        XCTAssertEqual(powerKnowledge(facts, now: later, settings: settings),
                       .was(false, at: now.addingTimeInterval(-30), source: .ourRead))
        // With no stored history (first launch) the cloud's kept value still shows, as a "was".
        var fresh = facts
        fresh.ourRead = nil
        XCTAssertEqual(powerKnowledge(fresh, now: now, settings: settings), .was(true, at: at(13, 12, 20, 12), source: .lastReport))
    }

    func testLANReadIsLiveOnlyInsideItsFreshWindow() {
        var facts = ReachFacts(hasLANPath: true, lanAnsweredAt: now, cloudOnline: false,
                               ourRead: OurRead(power: true, at: now, via: .lan))
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .live(true, via: .lan))
        let later = now.addingTimeInterval(settings.lanFreshSeconds + 1)
        XCTAssertEqual(state(facts, now: later, settings: settings), .notResponding)
        XCTAssertEqual(powerKnowledge(facts, now: later, settings: settings), .was(true, at: now, source: .ourRead))
        facts.ourRead = nil
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .unknown)
    }

    func testAWriteSentButNeverConfirmedLeavesTheValueUnknown() {
        let written = now
        var facts = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(13, 12, 20, 12),
                               bluetoothHeardAt: now, ourRead: OurRead(power: false, at: now.addingTimeInterval(-90), via: .bluetooth),
                               cloudKeptPower: true, unconfirmedWriteAt: written)
        XCTAssertEqual(powerKnowledge(facts, now: now, settings: settings), .unknown, "never the value we asked for, nor the old one")
        facts.ourRead = OurRead(power: true, at: written.addingTimeInterval(5), via: .bluetooth)
        XCTAssertEqual(powerKnowledge(facts, now: written.addingTimeInterval(6), settings: settings), .live(true, via: .bluetooth),
                       "a newer confirmed read ends the unknown")
    }

    // MARK: - Nearby hold (R6)

    private func heardFacts(heardAt: Date, failedAt: Date? = nil) -> ReachFacts {
        ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(13, 12, 20, 0),
                   bluetoothHeardAt: heardAt, lastProbeFailedAt: failedAt)
    }

    func testNearbyHoldSurvivesTheThirtySecondRouterGapAndEndsOnSilence() {
        let heardAt = now
        let facts = heardFacts(heardAt: heardAt)
        for gap in [0.0, 30, 31, 120, settings.nearbyHoldSeconds] {
            XCTAssertEqual(state(facts, now: heardAt.addingTimeInterval(gap), settings: settings), .nearby, "silent \(gap) s")
        }
        XCTAssertEqual(state(facts, now: heardAt.addingTimeInterval(settings.nearbyHoldSeconds + 1), settings: settings),
                       .notResponding, "silent for longer than the hold")
    }

    func testAFailedProbeAfterTheLastAdvertEndsTheHold() {
        let heardAt = now
        let failed = heardAt.addingTimeInterval(10)
        XCTAssertEqual(state(heardFacts(heardAt: heardAt, failedAt: failed), now: heardAt.addingTimeInterval(20), settings: settings),
                       .notResponding)
        XCTAssertEqual(state(heardFacts(heardAt: heardAt, failedAt: heardAt.addingTimeInterval(-10)), now: heardAt.addingTimeInterval(20),
                             settings: settings), .nearby, "a failure before the advert does not end the hold")
        XCTAssertEqual(state(heardFacts(heardAt: failed.addingTimeInterval(5), failedAt: failed), now: failed.addingTimeInterval(8),
                             settings: settings), .nearby, "a new advert after the failure restores it")
    }

    func testBluetoothAloneNeverGivesReady() {
        let cases: [ReachFacts] = [
            ReachFacts(hasLANPath: false, cloudOnline: false, bluetoothHeardAt: now),
            ReachFacts(hasLANPath: false, cloudOnline: nil, bluetoothHeardAt: now),
            ReachFacts(hasLANPath: true, cloudOnline: false, bluetoothHeardAt: now, ourRead: OurRead(power: true, at: now, via: .bluetooth)),
            ReachFacts(hasLANPath: false, bluetoothHeardAt: now, bluetoothOnly: true,
                       ourRead: OurRead(power: true, at: now, via: .bluetooth))
        ]
        for facts in cases {
            let got = state(facts, now: now, settings: settings)
            XCTAssertEqual(got, .nearby)
            XCTAssertFalse(got.isReady)
        }
    }

    func testBluetoothOnlyDeviceIsNeverQuiet() {
        let facts = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: at(25, 2, 12, 0), bluetoothOnly: true)
        XCTAssertEqual(state(facts, now: now, settings: settings), .notResponding)
    }

    // MARK: - Checking, quiet

    func testCheckingWhenNothingIsKnownOrAProbeRuns() {
        XCTAssertEqual(state(ReachFacts(hasLANPath: false), now: now, settings: settings), .checking)
        let probing = ReachFacts(hasLANPath: true, lanAnsweredAt: now, cloudOnline: true, probing: true)
        XCTAssertEqual(state(probing, now: now, settings: settings), .checking)
    }

    func testGoneQuietNeedsAnOfflineCloudAndAnOldEnoughReport() {
        let days = settings.quietAfterDays
        let edge = now.addingTimeInterval(-days * 24 * 3600)
        let justInside = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: edge.addingTimeInterval(60))
        let justOutside = ReachFacts(hasLANPath: false, cloudOnline: false, cloudLastReport: edge.addingTimeInterval(-60))
        let unreported = ReachFacts(hasLANPath: false, cloudOnline: false)
        XCTAssertEqual(state(justInside, now: now, settings: settings), .notResponding)
        XCTAssertEqual(state(justOutside, now: now, settings: settings), .goneQuiet)
        XCTAssertEqual(state(unreported, now: now, settings: settings), .notResponding)
    }

    // MARK: - Tap outcomes (R4a)

    func testTapOutcomeFromWhatEachPathReported() {
        XCTAssertEqual(TapOutcome.decide([PathAttempt(path: .lan, result: .failed), PathAttempt(path: .cloud, result: .confirmed)]), .done)
        XCTAssertEqual(TapOutcome.decide([PathAttempt(path: .cloud, result: .failed), PathAttempt(path: .bluetooth, result: .writtenNotConfirmed)]),
                       .sentNotConfirmed(via: .bluetooth))
        XCTAssertEqual(TapOutcome.decide([PathAttempt(path: .cloud, result: .failed), PathAttempt(path: .bluetooth, result: .failed),
                                          PathAttempt(path: .cloud, result: .failed)]),
                       .didNotRespond(tried: [.cloud, .bluetooth]))
        XCTAssertEqual(TapOutcome.decide([]), .didNotRespond(tried: []))
        XCTAssertEqual(TapOutcome.decide([PathAttempt(path: .bluetooth, result: .writtenNotConfirmed), PathAttempt(path: .cloud, result: .confirmed)]),
                       .done, "a confirmation on any path wins")
    }
}

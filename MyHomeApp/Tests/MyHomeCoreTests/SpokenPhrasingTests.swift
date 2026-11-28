// baseline-guard:allow new test file, no prior baseline
import XCTest
@testable import MyHomeCore

final class SpokenPhrasingTests: XCTestCase {
    private func device(_ name: String) -> DeviceSummary {
        DeviceSummary(id: name.lowercased(), name: name, room: "Study", group: nil, kind: .light, capabilities: [.power],
                      reachability: .wifi, isControllable: true, isOn: nil, levelPercent: nil)
    }

    private func spoken(_ outcomes: [DeviceOutcome], command: DeviceCommand = .power(true)) -> String {
        let result = CommandResult(disposition: .executed, command: command, scope: nil, outcomes: outcomes, pendingRequest: nil)
        return AssistantReply(kind: .executed, text: result.spokenSummary, result: result, source: "grammar").spokenText
    }

    func testAllConfirmedSaysWhatWasDone() {
        XCTAssertEqual(spoken([DeviceOutcome(device: device("Desk Lamp"), status: .confirmed)]), "Turned on Desk Lamp.")
    }

    func testNoReplyDropsTimingAndRetryCount() {
        let outcome = DeviceOutcome(device: device("Desk Lamp"),
                                    status: .uncertain("gave no reply within 40s; it may still apply the change"), attempts: 3)
        XCTAssertEqual(spoken([outcome]), "Desk Lamp didn't answer.")
    }

    func testPartialSuccessIsOneShortSentence() {
        let outcomes = [DeviceOutcome(device: device("Desk Lamp"), status: .confirmed),
                        DeviceOutcome(device: device("Fan"), status: .denied("is offline (no live WiFi, cloud or Bluetooth path)"))]
        XCTAssertEqual(spoken(outcomes), "Done, but Fan is offline.")
    }

    func testOnlyUnverifiedSaysSent() {
        XCTAssertEqual(spoken([DeviceOutcome(device: device("Back"), status: .unverified("sent over Bluetooth; no advert yet"))]),
                       "Sent to Back.")
    }

    func testManyDevicesAreCountedNotListed() {
        let outcomes = ["A", "B", "C"].map { DeviceOutcome(device: device($0), status: .uncertain("gave no reply")) }
        XCTAssertEqual(spoken(outcomes), "3 lights didn't answer.")
    }

    func testErrorAndQuestionKeepOnlyFirstClauseWithoutAsides() {
        XCTAssertEqual(AssistantReply(kind: .error, text: "That took too long; the device may still apply it.", source: "grammar").spokenText,
                       "That took too long.")
        XCTAssertEqual(AssistantReply(kind: .ambiguous, text: "Which one: Fan or Lamp? (Heater is offline.)", source: "grammar").spokenText,
                       "Which one: Fan or Lamp?")
    }

    func testStatusKeepsAllSentences() {
        XCTAssertEqual(AssistantReply(kind: .status, text: "Fan is on. Lamp is off.", source: "grammar").spokenText,
                       "Fan is on. Lamp is off.")
    }
}

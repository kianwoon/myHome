import XCTest
@testable import MyHomeCore

final class HotwordEchoTests: XCTestCase {
    private let hotwords = ["Air filter", "Dining fan", "Dining room", "Downlight", "Study fan", "Study light",
                            "Study room", "Curtain", "Water"]

    func testEchoedHotwordListIsRejected() {
        let echoed = "Air filter. Dining fan. Dining room. Downlight. Eight five seven. Study fan. Study light. "
            + "Study room. Study room. Curtain. Water."
        XCTAssertTrue(HotwordEcho.isEcho(echoed, hotwords: hotwords, audioSeconds: 20))
        XCTAssertTrue(HotwordEcho.isEcho(echoed, hotwords: hotwords, audioSeconds: 2.016))
    }

    func testNormalCommandWithSameHotwordsIsAccepted() {
        XCTAssertFalse(HotwordEcho.isEcho("dim the study room light to fifty percent", hotwords: hotwords,
                                          audioSeconds: 2.0))
    }

    func testShortNormalTranscriptIsAccepted() {
        XCTAssertFalse(HotwordEcho.isEcho("Water", hotwords: hotwords, audioSeconds: 0.8))
        XCTAssertFalse(HotwordEcho.isEcho("", hotwords: hotwords, audioSeconds: 1))
    }

    func testImplausibleSpeechRateIsRejectedWithoutHotwords() {
        let text = String(repeating: "a", count: 392)
        XCTAssertTrue(HotwordEcho.isEcho(text, hotwords: [], audioSeconds: 2.016))
        XCTAssertFalse(HotwordEcho.isEcho(text, hotwords: [], audioSeconds: 60))
    }

    func testHotwordBiasDefaultsOffAndListIsBounded() {
        XCTAssertFalse(AppSettings.defaultSpeechHotwordBias)
        let suite = UserDefaults(suiteName: "HotwordEchoTests-\(UUID().uuidString)")!
        XCTAssertFalse(AppSettings.speechHotwordBias(from: suite))
        XCTAssertLessThanOrEqual(AppSettings.speechMaxHotwords, 20)
    }

    func testDismissWordsLeadTheHintsAndShareTheCap() {
        let suite = UserDefaults(suiteName: "HotwordEchoTests-\(UUID().uuidString)")!
        XCTAssertTrue(AppSettings.speechDismissHotwords(from: suite), "dismiss words are hinted by default")
        XCTAssertEqual(AppSettings.speechDismissHotwordLimit(from: suite), AppSettings.defaultSpeechDismissHotwordLimit)
        suite.set(99, forKey: AppSettings.speechDismissHotwordLimitKey)
        XCTAssertEqual(AppSettings.speechDismissHotwordLimit(from: suite), AppSettings.speechDismissHotwordLimitRange.upperBound)
        let picked = HotwordList.select(leading: ["ignore", "Ignore", "cancel", "dismiss"], rest: ["Study Fan", "bath, light", "Attic"],
                                        limit: 2, leadingLimit: 2)
        XCTAssertEqual(picked, ["ignore", "cancel", "Attic", "bath light"],
                       "leading in order, deduped, own cap; devices sorted and keep their full cap")
        XCTAssertEqual(HotwordList.format(["b", "a, x", "a x"]), "a x,b", "format keeps its sorted, deduped output")
    }

    func testAShortDismissWordIsNotAnEcho() {
        let hints = HotwordList.select(leading: ["ignore", "cancel", "dismiss"], rest: ["Study Fan"])
        XCTAssertFalse(HotwordEcho.isEcho("Ignore.", hotwords: hints, audioSeconds: 1.2))
    }
}

final class QwenLanguageTests: XCTestCase {
    func testLocaleMapsToQwenLanguageName() {
        XCTAssertEqual(QwenLanguage.name(for: "en-GB"), "English")
        XCTAssertEqual(QwenLanguage.name(for: "zh-Hans"), "Chinese")
    }
}

final class SpokenReplyLanguageTests: XCTestCase {
    func testReplyLanguageIsDetectedFromText() {
        XCTAssertEqual(SpeechResponder.dominantLanguage(of: "一切安好，随时听候差遣。请问府上有何吩咐？")?.prefix(2), "zh")
        XCTAssertEqual(SpeechResponder.dominantLanguage(of: "The study fan is now at speed two."), "en")
    }
}

final class SpokenReplySegmentTests: XCTestCase {
    func testMixedReplyIsSplitPerLanguage() {
        let mixed = "书房已亮着的三盏灯均已确认调至百分之四十，书房后侧有一盏灯无法确认。 Not done: study room Bluetooth: light not seen recently — move closer or wait a moment."
        let parts = SpeechResponder.segments(of: mixed)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.first?.language?.prefix(2), "zh")
        XCTAssertEqual(parts.last?.language, "en")
    }

    func testSingleLanguageReplyStaysOneUtterance() {
        XCTAssertEqual(SpeechResponder.segments(of: "The study fan is now at speed two.").count, 1)
    }
}

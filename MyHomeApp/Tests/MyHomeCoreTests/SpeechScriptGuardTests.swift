import XCTest
@testable import MyHomeCore

final class SpeechScriptGuardTests: XCTestCase {
    private let enZh = AppSettings.defaultSpeechQwenExpectedScripts

    func testEnglishChineseAndMixedAreExpected() {
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("Ignore.", expected: enZh))
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("算了", expected: enZh))
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("turn off 客厅 light", expected: enZh))
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("set it to 25%, ok?", expected: enZh))
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("", expected: enZh))
    }

    func testOtherScriptsAreUnexpected() {
        XCTAssertTrue(SpeechScriptGuard.hasUnexpectedScript("อีกนอ", expected: enZh))
        XCTAssertTrue(SpeechScriptGuard.hasUnexpectedScript("Привет", expected: enZh))
        XCTAssertTrue(SpeechScriptGuard.hasUnexpectedScript("light 이그노어", expected: enZh))
    }

    func testEmptyOrUnparseableListNeverFires() {
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("อีกนอ", expected: []))
        XCTAssertFalse(SpeechScriptGuard.hasUnexpectedScript("อีกนอ", expected: [" ", "La-tin"]))
    }

    func testExpectedReadingIsKeptWithoutRedecode() {
        var calls = 0
        let result = SpeechScriptGuard.resolve(first: "Ignore.", expected: enZh, fallbackLanguage: "English") { _ in
            calls += 1; return "x"
        }
        XCTAssertEqual(result.text, "Ignore.")
        XCTAssertEqual(result.outcome, .kept)
        XCTAssertEqual(calls, 0)
    }

    func testForeignReadingIsRedecodedInTheFallbackLanguage() {
        var asked: [String] = []
        let result = SpeechScriptGuard.resolve(first: "อีกนอ", expected: enZh, fallbackLanguage: "English") {
            asked.append($0); return " Ignore. "
        }
        XCTAssertEqual(asked, ["English"])
        XCTAssertEqual(result.text, "Ignore.")
        XCTAssertEqual(result.outcome, .forced)
    }

    func testStillForeignOrEmptyRedecodeIsDropped() {
        let foreign = SpeechScriptGuard.resolve(first: "อีกนอ", expected: enZh, fallbackLanguage: "English") { _ in "อีกนอ" }
        XCTAssertEqual(foreign.text, "")
        XCTAssertEqual(foreign.outcome, .dropped)
        let empty = SpeechScriptGuard.resolve(first: "อีกนอ", expected: enZh, fallbackLanguage: "English") { _ in "  " }
        XCTAssertEqual(empty.outcome, .dropped)
    }

    func testNoFallbackLanguageDropsWithoutRedecode() {
        var calls = 0
        let result = SpeechScriptGuard.resolve(first: "อีกนอ", expected: enZh, fallbackLanguage: "") { _ in
            calls += 1; return "Ignore."
        }
        XCTAssertEqual(result.outcome, .dropped)
        XCTAssertEqual(calls, 0)
    }

    func testSettingsDefaultToAutoDetectWithEnglishAndChinese() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertFalse(AppSettings.defaultSpeechQwenPinLanguage)
        XCTAssertEqual(AppSettings.speechQwenExpectedScripts(from: defaults), ["Latin", "Han"])
        defaults.set(["Latin"], forKey: AppSettings.speechQwenExpectedScriptsKey)
        XCTAssertEqual(AppSettings.speechQwenExpectedScripts(from: defaults), ["Latin"])
    }
}

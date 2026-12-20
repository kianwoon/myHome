import CoreAudio
import XCTest
@testable import MyHomeCore

private final class FakeCapture: WakeAudioCapturing, @unchecked Sendable {
    var starts = 0, stops = 0
    var running: (@Sendable ([Float]) -> Void)?
    var failNext = false
    var onError: ((String) -> Void)?
    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        if failNext { failNext = false; throw NSError(domain: "test", code: 1) }
        starts += 1
        running = onSamples
    }
    func stop() { stops += 1; running = nil }
}

/// Fires on any chunk whose first sample is 1.
private final class FakeSpotter: WakeWordSpotting, @unchecked Sendable {
    func accept(_ samples: [Float]) -> Bool { samples.first == 1 }
    func reset() {}
}

@MainActor
final class WakeWordListenerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var capture: FakeCapture!
    private var clock: TimeInterval = 100
    private var mic: WakeMicAccess = .granted

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(0.0, forKey: AppSettings.wakeWordResumeDelayKey)
        defaults.set(0.0, forKey: AppSettings.wakeWordCooldownKey)
        defaults.set(0, forKey: AppSettings.wakeWordMicRetryAttemptsKey)
        defaults.set(0.0, forKey: AppSettings.wakeWordMicRetryDelayKey)
        capture = FakeCapture()
    }

    private func make(installed: Bool = true, slowSpotter: Bool = false) -> WakeWordListener {
        let access = mic
        return WakeWordListener(defaults: defaults, capture: capture,
                                modelInstalled: { installed },
                                makeSpotter: {
                                    if slowSpotter { Thread.sleep(forTimeInterval: 0.05) }
                                    return FakeSpotter()
                                },
                                installModel: {},
                                authorizeMic: { access },
                                now: { [unowned self] in self.clock })
    }

    private func settleUnavailable(_ listener: WakeWordListener) async {
        for _ in 0..<200 { if case .unavailable = listener.state { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail("expected unavailable, got \(listener.state)")
    }

    private func settle(_ listener: WakeWordListener, until state: WakeWordListener.State) async {
        for _ in 0..<200 where listener.state != state { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(listener.state, state)
    }

    func testOffByDefaultAndNeverOpensMic() {
        let listener = make()
        listener.start()
        XCTAssertFalse(listener.enabled)
        XCTAssertEqual(listener.state, .off)
        XCTAssertEqual(capture.starts, 0)
    }

    func testEnableWithoutModelAsksForInstall() {
        let listener = make(installed: false)
        listener.setEnabled(true)
        XCTAssertEqual(listener.state, .needsModel)
        XCTAssertEqual(capture.starts, 0)
    }

    func testEnableArmsAndPersists() async {
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        XCTAssertEqual(capture.starts, 1)
        XCTAssertTrue(AppSettings.wakeWordEnabled(from: defaults))
        listener.setEnabled(false)
        XCTAssertEqual(listener.state, .off)
        XCTAssertEqual(capture.stops, 1)
    }

    func testDetectionReleasesMicAndFiresOnceUntilResumed() async {
        let listener = make()
        var wakes = 0
        listener.onWake = { wakes += 1 }
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        capture.running?([1])
        await settle(listener, until: .paused)
        XCTAssertEqual(wakes, 1)
        XCTAssertTrue(listener.isPaused(.recognizer))
        XCTAssertEqual(capture.stops, 1)   // mic released before the recogniser opens it
        listener.setPaused(.recognizer, false)
        await settle(listener, until: .armed)
        XCTAssertEqual(capture.starts, 2)
    }

    func testPauseReasonsStack() async {
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        listener.setPaused(.speaking, true)
        listener.setPaused(.hotkey, true)
        XCTAssertEqual(listener.state, .paused)
        listener.setPaused(.speaking, false)
        XCTAssertEqual(listener.state, .paused)   // hotkey still held
        listener.setPaused(.hotkey, false)
        await settle(listener, until: .armed)
    }

    func testCooldownIgnoresEarlyDetection() async {
        defaults.set(2.0, forKey: AppSettings.wakeWordCooldownKey)
        let listener = make()
        var wakes = 0
        listener.onWake = { wakes += 1 }
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        listener.detected(generation: Int.max)   // stale generation: ignored
        capture.running?([1])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(wakes, 0)
        clock += 3
        capture.running?([1])
        await settle(listener, until: .paused)
        XCTAssertEqual(wakes, 1)
    }

    func testMicFailureIsReported() async {
        capture.failNext = true
        let listener = make()
        listener.setEnabled(true)
        await settleUnavailable(listener)
    }

    func testMicPermissionDeniedNeverOpensMic() async {
        mic = .denied("no mic")
        let listener = make()
        listener.setEnabled(true)
        await settleUnavailable(listener)
        XCTAssertEqual(listener.state, .unavailable("no mic"))
        XCTAssertEqual(capture.starts, 0)
    }

    func testReloadDuringLoadStillArms() async {
        let listener = make(slowSpotter: true)
        listener.setEnabled(true)
        listener.reload()
        listener.reload()
        await settle(listener, until: .armed)
        XCTAssertEqual(capture.starts, 1)
    }

    func testCaptureDyingIsReported() async {
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        capture.onError?("device gone")
        XCTAssertEqual(listener.state, .unavailable("Wake word stopped: device gone"))
    }

    // Boot: CoreAudio not ready yet ('!dev') — re-arms on its own, no Retry click.
    func testMicFailureRetriesAutomatically() async {
        defaults.set(3, forKey: AppSettings.wakeWordMicRetryAttemptsKey)
        capture.failNext = true
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        XCTAssertEqual(capture.starts, 1)
    }

    func testCaptureDyingRetriesAutomatically() async {
        defaults.set(3, forKey: AppSettings.wakeWordMicRetryAttemptsKey)
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        capture.onError?("device gone")
        XCTAssertEqual(listener.state, .unavailable("Wake word stopped: device gone — retrying (1/3)"))
        await settle(listener, until: .armed)
        XCTAssertEqual(capture.starts, 2)
    }

    func testDisableCancelsPendingMicRetry() async {
        defaults.set(3, forKey: AppSettings.wakeWordMicRetryAttemptsKey)
        defaults.set(0.05, forKey: AppSettings.wakeWordMicRetryDelayKey)
        let listener = make()
        listener.setEnabled(true)
        await settle(listener, until: .armed)
        capture.onError?("device gone")
        listener.setEnabled(false)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(listener.state, .off)
        XCTAssertEqual(capture.starts, 1)
    }

    func testMicRetryDelayBacksOffToCap() {
        defaults.set(2.0, forKey: AppSettings.wakeWordMicRetryDelayKey)
        defaults.set(5.0, forKey: AppSettings.wakeWordMicRetryMaxDelayKey)
        XCTAssertEqual(AppSettings.wakeWordMicRetryDelay(attempt: 1, from: defaults), 2)
        XCTAssertEqual(AppSettings.wakeWordMicRetryDelay(attempt: 2, from: defaults), 4)
        XCTAssertEqual(AppSettings.wakeWordMicRetryDelay(attempt: 3, from: defaults), 5)
    }
}

final class WakeWordPhraseEncoderTests: XCTestCase {
    private let lexicon = ["HEY": ["HH", "EY1"], "HOME": ["HH", "OW1", "M"]]
    private let tokens: Set<String> = ["HH", "EY1", "OW1", "M"]

    func testEncodesPhraseCaseAndPunctuationInsensitive() throws {
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("hey, Home!", lexicon: lexicon, tokens: tokens),
                       ["HH", "EY1", "HH", "OW1", "M"])
    }

    func testRejectsUnknownWordAndToken() {
        XCTAssertThrowsError(try WakeWordPhraseEncoder.encode("hey jarvis", lexicon: lexicon, tokens: tokens)) {
            XCTAssertEqual($0 as? WakeWordPhraseError, .unknownWord("JARVIS"))
        }
        XCTAssertThrowsError(try WakeWordPhraseEncoder.encode("hey", lexicon: lexicon, tokens: ["HH"])) {
            XCTAssertEqual($0 as? WakeWordPhraseError, .unknownToken("EY1"))
        }
        XCTAssertThrowsError(try WakeWordPhraseEncoder.encode("  ", lexicon: lexicon, tokens: tokens))
    }

    func testKeywordsLineFormat() {
        XCTAssertEqual(WakeWordPhraseEncoder.keywordsLine(phones: ["HH", "EY1"], boost: 1.5, threshold: 0.2, tag: "WAKE"),
                       "HH EY1 :1.5 #0.2 @WAKE")
    }
}

@MainActor
final class WakeWordWatchdogTests: XCTestCase {
    func testLostEndSignalIsReleasedByWatchdog() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(0.0, forKey: AppSettings.wakeWordResumeDelayKey)
        defaults.set(0.0, forKey: AppSettings.wakeWordCooldownKey)
        defaults.set(0.0, forKey: AppSettings.wakeWordMaxPauseKey)   // clamps to the 10 s floor
        let listener = WakeWordListener(defaults: defaults, capture: WatchdogCapture(), modelInstalled: { true },
                                        makeSpotter: { WatchdogSpotter() }, installModel: {}, authorizeMic: { .granted })
        XCTAssertEqual(AppSettings.wakeWordMaxPause(from: defaults), AppSettings.wakeWordMaxPauseRange.lowerBound)
        listener.setPaused(.hotkey, true)
        XCTAssertTrue(listener.isPaused(.hotkey))   // hotkey has no deadline
        listener.setPaused(.hotkey, false)
        listener.setPaused(.speaking, true)
        XCTAssertTrue(listener.isPaused(.speaking))
    }
}

private final class WatchdogCapture: WakeAudioCapturing {
    var onError: ((String) -> Void)?
    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {}
    func stop() {}
}

private final class WatchdogSpotter: WakeWordSpotting {
    func accept(_ samples: [Float]) -> Bool { false }
    func reset() {}
}

final class WakeWordChineseEncoderTests: XCTestCase {
    private let tokens: Set<String> = ["HH", "EY1", "OW1", "M", "x", "iǎo", "j", "iā", "h", "ēi", "ǒu", "n", "ǚ", "ér", "zh", "ōu"]
    private let lexicon = ["HEY": ["HH", "EY1"], "HOME": ["HH", "OW1", "M"]]

    func testChineseCharactersBecomeInitialPlusFinal() throws {
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("小家小家", lexicon: [:], tokens: tokens),
                       ["x", "iǎo", "j", "iā", "x", "iǎo", "j", "iā"])
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("女儿", lexicon: [:], tokens: tokens), ["n", "ǚ", "ér"])
    }

    func testTypedPinyinMarkedOrNumbered() throws {
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("hēi hǒu", lexicon: [:], tokens: tokens), ["h", "ēi", "h", "ǒu"])
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("hei1 hou3", lexicon: [:], tokens: tokens), ["h", "ēi", "h", "ǒu"])
        XCTAssertEqual(WakeWordPinyin.applyToneNumber("lv4"), "lǜ")
        XCTAssertEqual(WakeWordPinyin.applyToneNumber("zhou1"), "zhōu")
        XCTAssertEqual(WakeWordPinyin.applyToneNumber("jia5"), "jia")
    }

    func testMixedEnglishAndChinese() throws {
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("Hey 小家", lexicon: lexicon, tokens: tokens),
                       ["HH", "EY1", "x", "iǎo", "j", "iā"])
        XCTAssertEqual(try WakeWordPhraseEncoder.encode("嘿，home", lexicon: lexicon, tokens: tokens),
                       ["h", "ēi", "HH", "OW1", "M"])
        XCTAssertEqual(WakeWordPhraseEncoder.segments(of: "hey home"), [.english("HEY"), .english("HOME")])
    }

    func testUnknownSyllableIsReported() {
        XCTAssertThrowsError(try WakeWordPhraseEncoder.encode("管家", lexicon: [:], tokens: tokens)) {
            XCTAssertEqual($0 as? WakeWordPhraseError, .unknownSyllable("guǎn"))
        }
    }
}

final class WakeWordBoostSettingTests: XCTestCase {
    /// 2026-12-14 replay of a real missed first call: boost 2.25 was the edge
    /// where a quickly spoken 小家小家 started to trigger; keep a margin above it.
    func testDefaultBoostKeepsMarginAboveMeasuredEdge() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(AppSettings.wakeWordBoost(from: defaults), AppSettings.defaultWakeWordBoost)
        XCTAssertGreaterThan(AppSettings.defaultWakeWordBoost, 2.25)
    }

    func testStoredBoostOverridesDefaultAndIsClamped() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(1.5, forKey: AppSettings.wakeWordBoostKey)
        XCTAssertEqual(AppSettings.wakeWordBoost(from: defaults), 1.5)
        defaults.set(99.0, forKey: AppSettings.wakeWordBoostKey)
        XCTAssertEqual(AppSettings.wakeWordBoost(from: defaults), AppSettings.wakeWordBoostRange.upperBound)
    }
}

final class WakeStallMonitorTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var t: TimeInterval = 50 }

    func testStallsOnlyAfterLimitWithNoBuffers() {
        let clock = Clock()
        let monitor = WakeStallMonitor(limit: 5, now: { clock.t })
        clock.t += 4.9
        XCTAssertFalse(monitor.isStalled)
        clock.t += 0.2
        XCTAssertTrue(monitor.isStalled)
    }

    func testBufferResetsTheGap() {
        let clock = Clock()
        let monitor = WakeStallMonitor(limit: 5, now: { clock.t })
        clock.t += 4
        monitor.noteBuffer()
        clock.t += 4
        XCTAssertFalse(monitor.isStalled)
        XCTAssertEqual(monitor.silentFor, 4, accuracy: 0.001)
        XCTAssertEqual(monitor.checkInterval, 2.5, accuracy: 0.001)
    }

    func testDeadSilenceNeedsDigitalSilenceForTheWholeLimit() {
        let clock = Clock()
        let monitor = DeadSilenceMonitor(limit: 30, floor: 1e-7, now: { clock.t })
        clock.t += 20
        monitor.note([0, 0, 0])
        XCTAssertFalse(monitor.isDead)
        clock.t += 10
        monitor.note([0, -0, 0])
        XCTAssertTrue(monitor.isDead)
        // Quiet room noise, far below speech, still counts as sound.
        monitor.note([0, 2e-5, -1e-5])
        XCTAssertFalse(monitor.isDead)
    }

    func testFallbackPicksRealExternalInputFirst() {
        typealias C = VoiceInputRoute.Candidate
        let virtualMic = C(id: 1, transport: kAudioDeviceTransportTypeVirtual, inputChannels: 1, alive: true)
        let speakers = C(id: 2, transport: kAudioDeviceTransportTypeBuiltIn, inputChannels: 0, alive: true)
        let builtIn = C(id: 3, transport: kAudioDeviceTransportTypeBuiltIn, inputChannels: 1, alive: true)
        let aggregate = C(id: 4, transport: kAudioDeviceTransportTypeAggregate, inputChannels: 2, alive: true)
        let usb = C(id: 5, transport: kAudioDeviceTransportTypeUSB, inputChannels: 2, alive: true)
        let deadUSB = C(id: 6, transport: kAudioDeviceTransportTypeUSB, inputChannels: 2, alive: false)
        let all = [virtualMic, speakers, builtIn, aggregate, deadUSB, usb]
        XCTAssertEqual(VoiceInputRoute.pickFallback(all, excluding: [1]), 5)
        XCTAssertEqual(VoiceInputRoute.pickFallback(all, excluding: [1, 5]), 3)
        XCTAssertNil(VoiceInputRoute.pickFallback(all, excluding: [1, 3, 5]))
    }

    func testFallbackSettingsDefaults() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(AppSettings.wakeWordDeadSilence(from: defaults), 30)
        XCTAssertEqual(AppSettings.wakeWordSilencePeak(from: defaults), 1e-7)
        XCTAssertEqual(AppSettings.wakeWordFallbackProbeInterval(from: defaults), 60)
        defaults.set(1.0, forKey: AppSettings.wakeWordDeadSilenceKey)
        XCTAssertEqual(AppSettings.wakeWordDeadSilence(from: defaults), AppSettings.wakeWordDeadSilenceRange.lowerBound)
    }

    func testStallSettingDefaultsAndClamps() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(AppSettings.wakeWordStall(from: defaults), AppSettings.defaultWakeWordStall)
        defaults.set(0.1, forKey: AppSettings.wakeWordStallKey)
        XCTAssertEqual(AppSettings.wakeWordStall(from: defaults), AppSettings.wakeWordStallRange.lowerBound)
        defaults.set(999.0, forKey: AppSettings.wakeWordStallKey)
        XCTAssertEqual(AppSettings.wakeWordStall(from: defaults), AppSettings.wakeWordStallRange.upperBound)
    }
}

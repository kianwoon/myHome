import AVFoundation
import Foundation
import Speech

/// Press-to-talk speech recognition: AVAudioEngine feeds an SFSpeechRecognizer.
/// The locale and the on-device requirement come from `VoiceConfig`. `start()`
/// begins listening, `finish()` stops the microphone and returns the final text.
@MainActor
final class SpeechListener: ObservableObject {
    /// Samples per tap callback; an audio-engine tuning value, not a setting.
    private static let tapBufferSize: AVAudioFrameCount = 1024

    @Published private(set) var transcript = ""
    @Published private(set) var isListening = false

    private let recognizer: SFSpeechRecognizer?
    private let onDevice: Bool
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var waiter: CheckedContinuation<Void, Never>?
    private var recognitionDone = false

    init(voice: VoiceConfig) {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: voice.speechLocale))
        onDevice = voice.requiresOnDeviceRecognition
    }

    func start() async throws {
        guard !isListening else { return }
        try await authorize()
        guard let recognizer = recognizer, recognizer.isAvailable else { throw SpeechError.recognizerUnavailable }
        if onDevice && !recognizer.supportsOnDeviceRecognition { throw SpeechError.onDeviceUnsupported }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDevice
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
            let format = engine.inputNode.outputFormat(forBus: 0)
            // No input device (or a simulator without a mic) reports a zero format; tapping it would crash.
            guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noMicrophone }
            engine.inputNode.installTap(onBus: 0, bufferSize: Self.tapBufferSize, format: format) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch let error as SpeechError {
            throw error
        } catch {
            stopAudio()
            throw SpeechError.audioFailed
        }
        self.request = request
        transcript = ""
        recognitionDone = false
        isListening = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in self?.received(text, final: final) }
        }
    }

    /// Stops the microphone and waits for the recognizer's last word.
    func finish() async -> String {
        guard isListening else { return transcript }
        isListening = false
        stopAudio()
        request?.endAudio()
        if !recognitionDone {
            await withCheckedContinuation { waiter = $0 }
        }
        task = nil
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return transcript.trimmed
    }

    private func received(_ text: String?, final: Bool) {
        if let text = text { transcript = text }
        guard final else { return }
        recognitionDone = true
        waiter?.resume()
        waiter = nil
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    private func authorize() async throws {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { throw SpeechError.speechPermissionDenied }
        guard await AVAudioApplication.requestRecordPermission() else { throw SpeechError.microphonePermissionDenied }
    }
}

import Foundation

/// Speech, history and model-settings knobs, read from the plist's `voice`
/// dictionary. Nothing is defaulted in code: a missing or empty required key
/// is a config error naming the key. The optional voice id and rate mean "the
/// system default" when absent.
struct VoiceConfig: Decodable, Equatable, Sendable {
    /// BCP-47 locale the speech recognizer listens in, e.g. "en-US".
    let speechLocale: String
    /// Recognize on the device only (no audio leaves the phone).
    let requiresOnDeviceRecognition: Bool
    /// AVSpeechSynthesisVoice identifier; nil = the system default voice.
    let voiceIdentifier: String?
    /// AVSpeechUtterance rate (0...1); nil = the system default rate.
    let speechRate: Float?
    /// How many of the latest exchanges are passed to the model as context.
    let historyTurns: Int
    /// Keychain service that holds the model providers' API keys.
    let keychainService: String
    /// UserDefaults key of the saved provider list and selection.
    let providersDefaultsKey: String
    /// Model-facing description per tool (and per tool argument as `tool.argument`).
    let toolDescriptions: [String: String]

    func description(_ key: String) -> String { toolDescriptions[key] ?? "" }

    /// Throws the offending key name.
    func validate() throws {
        let texts: [(CodingKeys, String)] = [
            (.speechLocale, speechLocale), (.keychainService, keychainService), (.providersDefaultsKey, providersDefaultsKey)]
        for (key, value) in texts where value.trimmed.isEmpty { throw AppConfig.Failure.invalid(key.rawValue) }
        if historyTurns < 0 { throw AppConfig.Failure.invalid(CodingKeys.historyTurns.rawValue) }
        if let rate = speechRate, rate < 0 || rate > 1 { throw AppConfig.Failure.invalid(CodingKeys.speechRate.rawValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case speechLocale, requiresOnDeviceRecognition, voiceIdentifier, speechRate, historyTurns
        case keychainService, providersDefaultsKey, toolDescriptions
    }
}

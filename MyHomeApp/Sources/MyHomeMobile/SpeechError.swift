import Foundation

/// Why listening could not start or produced nothing; `text` is the localized wording.
enum SpeechError: Error, Equatable {
    case speechPermissionDenied
    case microphonePermissionDenied
    case recognizerUnavailable
    case onDeviceUnsupported
    case noMicrophone
    case audioFailed
    case nothingHeard

    /// True when the fix is in the iOS Settings app (permissions).
    var needsSystemSettings: Bool { self == .speechPermissionDenied || self == .microphonePermissionDenied }

    var text: String {
        switch self {
        case .speechPermissionDenied: return String(localized: "error.speech.permission")
        case .microphonePermissionDenied: return String(localized: "error.speech.microphone")
        case .recognizerUnavailable: return String(localized: "error.speech.unavailable")
        case .onDeviceUnsupported: return String(localized: "error.speech.onDevice")
        case .noMicrophone: return String(localized: "error.speech.noMic")
        case .audioFailed: return String(localized: "error.speech.audio")
        case .nothingHeard: return String(localized: "error.speech.nothing")
        }
    }
}

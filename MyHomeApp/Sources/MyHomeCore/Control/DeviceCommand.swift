// Unified device-control API — semantic command model.
//
// A DeviceCommand says WHAT the user wants ("power on", "level 50%") without
// naming a dp, a transport or a vendor. CapabilityMap turns it into the exact
// write the dashboard would perform; DeviceController runs policy, executes
// through DeviceStore and verifies the published state.
import Foundation

/// Capability a device may expose, independent of transport and dp numbering.
public enum SemanticCapability: String, CaseIterable, Codable, Hashable, Sendable {
    case power
    /// Percent level: brightness for lights, position for curtains, gear
    /// fraction for fans.
    case level
    case color
    /// Percent warm (0) → cool (100).
    case colorTemperature
    /// Enum dp (work_mode, mode …) set by its declared string value.
    case mode
    /// Gear 1…max (numeric fans) or small/middle/large (string fans).
    case fanSpeed
    case openClose
    /// Start/stop audio on a speaker (radio, URL, file) and pause/resume it.
    case media
    /// Speaker volume percent (KEF native 0…100). Never a light brightness.
    case volume
    case mute
    /// Speaker source selection (Wi-Fi, TV, Optical …).
    case input
    /// One data point written as given (a scene step made on the iPhone or iPad). Never listed as
    /// something a device "can do": the write is checked against the device's own spec instead.
    case datapoint
}

public enum PlaybackAction: String, CaseIterable, Codable, Hashable, Sendable {
    case pause, resume, stop
}

public enum CoverAction: String, CaseIterable, Codable, Hashable, Sendable {
    case open, close, stop
}

public struct RGB: Equatable, Hashable, Codable, Sendable {
    public let red: Int
    public let green: Int
    public let blue: Int

    public init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var tuple: (red: Int, green: Int, blue: Int) { (red, green, blue) }
}

/// A transport-agnostic command. Percent values are 0…100; fan speed is a gear.
public enum DeviceCommand: Equatable, Hashable, Sendable {
    case power(Bool)
    case level(Int)
    case color(RGB)
    case colorTemperature(Int)
    case mode(String)
    case fanSpeed(Int)
    case cover(CoverAction)
    /// Spoken station name ("jazz"); empty or generic ("music") = last played / first preset.
    case play(String)
    case playback(PlaybackAction)
    case volume(Int)
    case mute(Bool)
    /// Spoken/wire input name, validated by CapabilityMap against the speaker's sources.
    case input(String)
    /// A Tuya data point and its raw value, exactly as a shared scene names them.
    case datapoint(dpId: String, value: DPSValue)

    public var capability: SemanticCapability {
        switch self {
        case .power: return .power
        case .level: return .level
        case .color: return .color
        case .colorTemperature: return .colorTemperature
        case .mode: return .mode
        case .fanSpeed: return .fanSpeed
        case .cover: return .openClose
        case .play, .playback: return .media
        case .volume: return .volume
        case .mute: return .mute
        case .input: return .input
        case .datapoint: return .datapoint
        }
    }

    /// Commands that change many devices at once are "high impact" only by
    /// count; a single command is never high impact by itself.
    public var isStateChanging: Bool { true }
}

/// Where a request came from. Policy is origin-agnostic except that `.url`
/// (myhome://say) and `.diagnostic` (`--say`) may never confirm a pending
/// plan; otherwise the origin is kept for logging and the reply style.
/// `.schedule` is a scene trigger firing on its own: nobody is there to answer
/// a question, so it can never confirm, and it is never learned as a habit.
public enum CommandOrigin: String, Codable, Hashable, Sendable {
    case text, voice, siri, model, dashboard, url, diagnostic, schedule

    /// Input any local process can inject (or a timer): never accepted as the household's "yes".
    public var canConfirm: Bool { self != .url && self != .diagnostic && self != .schedule }
}

/// Percent helpers shared by the capability map and the parsers.
public enum Percent {
    public static let range = 0...100

    public static func clamp(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Maps a percent onto a declared integer range, snapping to `step`.
    public static func scaled(_ percent: Int, to lower: Double, _ upper: Double, step: Double? = nil) -> Int {
        let fraction = Double(clamp(percent)) / Double(range.upperBound)
        var value = lower + fraction * (upper - lower)
        if let step = step, step > 0 {
            value = lower + ((value - lower) / step).rounded() * step
        }
        return Int(min(max(value, lower), upper).rounded())
    }

    /// Inverse of `scaled`: a raw dp value back to percent.
    public static func unscaled(_ value: Double, from lower: Double, _ upper: Double) -> Int {
        guard upper > lower else { return range.lowerBound }
        let fraction = (value - lower) / (upper - lower)
        return clamp(Int((fraction * Double(range.upperBound)).rounded()))
    }
}

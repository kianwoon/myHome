import Foundation

/// The names used in a scene's JSON inside the sync file. The iPhone and iPad app writes this layout
/// for its own store too; the Mac app converts to and from it.
public enum SharedSceneKey {
    public static let id = "id"
    public static let name = "name"
    public static let steps = "steps"
    /// SF Symbol the iPhone and iPad show on the scene's card.
    public static let icon = "icon"
    /// Extra phrases that run the scene (Mac).
    public static let phrases = "phrases"
    /// "Run automatically" times (the Mac runs them; the others only carry them).
    public static let triggers = "triggers"
    /// "Ask before running". Written only when it is on, so a scene without it keeps its bytes.
    public static let asksFirst = "asksFirst"
    public static let targetKey = "targetKey"
    public static let action = "action"
    public static let kind = "kind"
    public static let on = "on"
    public static let dpId = "dpId"
    public static let value = "value"
    public static let look = "look"
    public static let seconds = "seconds"
    public static let input = "input"
    public static let level = "level"
    public static let brightness = "brightness"
}

/// What a step does, as named in its action's `kind`.
public enum SharedSceneKind: String, Sendable {
    case power, datapoint, light, wait
    /// Speakers only.
    case input, volume, mute
    /// A Mac step with no equivalent the other apps can run (its device was not known when it was saved).
    case mac
}

/// How a step's `targetKey` names what it controls.
public enum SharedSceneTarget {
    public static let tuya = "tuya:"
    public static let speaker = "speaker:"
    public static let cast = "cast:"
    public static let lights = "briturn:"
    /// A whole room (iPhone and iPad).
    public static let room = "room:"
    /// A single light, which only the Mac lets a step name.
    public static let macDevice = "mac:"
}

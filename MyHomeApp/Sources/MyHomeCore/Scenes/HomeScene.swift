// baseline-guard:allow new source file, no prior baseline
// A scene: a saved, named routine of device steps the user runs with one
// phrase, one click or Siri. Steps name a device by id and carry a Codable
// subset of DeviceCommand, so a scene survives restarts and is replayed
// through the same DeviceController as every other command.
//
// Named HomeScene (not Scene) because SwiftUI.Scene is in scope in the app target.
import Foundation

/// The commands a scene step may carry: a Codable, editor-friendly subset of
/// DeviceCommand (no colour or media — those have no scene editor yet).
public enum SceneAction: Equatable, Hashable, Codable, Sendable {
    case power(Bool)
    case level(Int)
    case fanSpeed(Int)
    case mode(String)
    case volume(Int)
    case mute(Bool)
    /// A speaker input by wire value ("analog"); CapabilityMap validates it per device.
    case input(String)
    /// Curtains and blinds. Added after v1: a stored scene without it still decodes.
    case cover(CoverAction)

    public var command: DeviceCommand {
        switch self {
        case .power(let on): return .power(on)
        case .level(let percent): return .level(percent)
        case .fanSpeed(let gear): return .fanSpeed(gear)
        case .mode(let value): return .mode(value)
        case .volume(let percent): return .volume(percent)
        case .mute(let muted): return .mute(muted)
        case .input(let name): return .input(name)
        case .cover(let action): return .cover(action)
        }
    }

    /// The scene action for a command, nil when scenes cannot carry it (colour, media).
    public init?(_ command: DeviceCommand) {
        switch command {
        case .power(let on): self = .power(on)
        case .level(let percent): self = .level(percent)
        case .fanSpeed(let gear): self = .fanSpeed(gear)
        case .mode(let value): self = .mode(value)
        case .volume(let percent): self = .volume(percent)
        case .mute(let muted): self = .mute(muted)
        case .input(let name): self = .input(name)
        case .cover(let action): self = .cover(action)
        case .color, .colorTemperature, .play, .playback: return nil
        }
    }

    public var capability: SemanticCapability { command.capability }

    /// Short editor / HUD wording: "turn on", "level 50%", "input analog".
    public var summary: String {
        switch self {
        case .power(let on): return on ? "turn on" : "turn off"
        case .level(let percent): return "level \(percent)%"
        case .fanSpeed(let gear): return "fan speed \(gear)"
        case .mode(let value): return "mode \(value)"
        case .volume(let percent): return "volume \(percent)%"
        case .mute(let muted): return muted ? "mute" : "unmute"
        case .input(let name): return "input \(KEFInput(wireValue: name).labelOrRaw(name))"
        case .cover(let action): return action.rawValue
        }
    }
}

extension KEFInput {
    /// The editor label for a known input, the stored text otherwise.
    func labelOrRaw(_ raw: String) -> String {
        if case .unknown = self { return raw }
        return label
    }
}

public struct SceneStep: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: UUID
    /// A device id, or `groupPrefix + name` for a whole Briturn group: lights
    /// in a group share the group's name, so they are picked and run as one.
    public var deviceId: String
    public var action: SceneAction
    /// A timed pause instead of a device action. Added after v3: a stored step
    /// without the key is a device step. A wait has an empty `deviceId` and a
    /// placeholder `action` that nothing reads.
    public var waitSeconds: Int?

    /// True for a "Wait N s" step.
    public var isWait: Bool { waitSeconds != nil }

    /// A wait step, its length held to the configured range.
    public static func wait(seconds: Int, id: UUID = UUID()) -> SceneStep {
        var step = SceneStep(id: id, deviceId: "", action: .power(false))
        step.waitSeconds = AppSettings.clampedSceneWait(seconds)
        return step
    }

    /// "wait 20 s": the wording used in the editor, the HUD and the model's listing.
    public static func waitText(_ seconds: Int) -> String {
        // allow-hardcode: UI copy.
        "wait \(seconds) s"
    }

    // allow-hardcode: storage tag for a group target (not a device id).
    public static let groupPrefix = "briturn-group:"

    public static func groupTarget(_ group: String) -> String { groupPrefix + group }

    /// The Briturn group this step targets, nil for a single device.
    public static func groupName(of target: String) -> String? {
        target.hasPrefix(groupPrefix) ? String(target.dropFirst(groupPrefix.count)) : nil
    }

    public init(id: UUID = UUID(), deviceId: String, action: SceneAction) {
        self.id = id
        self.deviceId = deviceId
        self.action = action
    }

    private enum CodingKeys: String, CodingKey { case id, deviceId, action, waitSeconds }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        deviceId = try container.decode(String.self, forKey: .deviceId)
        action = try container.decode(SceneAction.self, forKey: .action)
        waitSeconds = try container.decodeIfPresent(Int.self, forKey: .waitSeconds)
    }
}

public extension HomeScene {
    /// Device steps only: the steps that name a device.
    var deviceSteps: [SceneStep] { steps.filter { !$0.isWait } }

    /// The same scene with every wait held to the configured range (applied when it is saved).
    func clampingWaits() -> HomeScene {
        guard steps.contains(where: { $0.isWait }) else { return self }
        var copy = self
        for index in copy.steps.indices {
            if let seconds = copy.steps[index].waitSeconds { copy.steps[index].waitSeconds = AppSettings.clampedSceneWait(seconds) }
        }
        return copy
    }
}

public struct HomeScene: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    /// Extra phrases that run the scene besides its name ("bedtime").
    public var phrases: [String]
    public var steps: [SceneStep]
    /// "Run automatically" times. Added after v2: a stored scene without the key decodes with none.
    public var triggers: [SceneTrigger]

    public init(id: UUID = UUID(), name: String, phrases: [String] = [], steps: [SceneStep] = [], triggers: [SceneTrigger] = []) {
        self.id = id
        self.name = name
        self.phrases = phrases
        self.steps = steps
        self.triggers = triggers
    }

    private enum CodingKeys: String, CodingKey { case id, name, phrases, steps, triggers }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        phrases = try container.decodeIfPresent([String].self, forKey: .phrases) ?? []
        steps = try container.decode([SceneStep].self, forKey: .steps)
        triggers = try container.decodeIfPresent([SceneTrigger].self, forKey: .triggers) ?? []
    }

    /// Triggers that can fire: enabled with at least one day.
    public var activeTriggers: [SceneTrigger] { triggers.filter { $0.enabled && !$0.weekdays.isEmpty } }

    /// The soonest run of any enabled trigger after `date`.
    public func nextRun(after date: Date, calendar: Calendar) -> Date? {
        triggers.compactMap { $0.nextOccurrence(after: date, calendar: calendar) }.min()
    }

    /// Name shown for a scene the user has not named yet.
    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.unnamedTitle : trimmed
    }

    // allow-hardcode: UI copy for a scene with no name.
    public static let unnamedTitle = "Untitled scene"
}

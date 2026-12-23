import BriturnCloud
import Foundation
import HomeSync
import TuyaCloud

/// A named list of steps the user runs with one tap (or by voice). Stored as
/// JSON, so decoding is forgiving: a missing field takes a default and a step
/// it cannot read is dropped instead of emptying every scene. The same JSON is
/// shared with the Mac, so what this app does not use (`extras`: the Mac's
/// phrases and times) is kept and written back.
struct MobileScene: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var steps: [MobileSceneStep]
    /// SF Symbol name chosen in the editor; nil (and any scene saved before icons) takes the
    /// theme's default icon.
    var icon: String?
    /// "Ask before running": starting the scene by tap or Siri asks first.
    var asksFirst = false
    /// Fields written by another app that this one has no use for.
    private(set) var extras = SyncExtras()

    init(id: UUID = UUID(), name: String = "", steps: [MobileSceneStep] = [], icon: String? = nil) {
        self.id = id
        self.name = name
        self.steps = steps
        self.icon = icon
    }

    /// The trimmed name, or "Untitled scene" while it is empty.
    var displayName: String {
        let trimmed = name.trimmed
        return trimmed.isEmpty ? String(localized: "scene.untitled") : trimmed
    }

    /// How many actions the scene has, as every app counts them: a wait is not one.
    var actionCount: Int { steps.filter { !$0.isWait }.count }

    private enum Keys: String, CodingKey, CaseIterable { case id, name, steps, icon, asksFirst }

    /// Decodes one step or nothing, so a bad element does not fail the array.
    private struct LossyStep: Decodable {
        let step: MobileSceneStep?
        init(from decoder: Decoder) throws { step = try? MobileSceneStep(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        let lossy = (try? container.decodeIfPresent([LossyStep].self, forKey: .steps)) ?? []
        steps = lossy.compactMap(\.step)
        icon = (try? container.decodeIfPresent(String.self, forKey: .icon)).flatMap { $0 }
        asksFirst = (try? container.decodeIfPresent(Bool.self, forKey: .asksFirst)).flatMap { $0 } ?? false
        extras = SyncExtras(from: decoder, excluding: Set(Keys.allCases.map(\.rawValue)))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(steps, forKey: .steps)
        try container.encodeIfPresent(icon, forKey: .icon)
        // Only when on: a scene without it keeps the bytes it had, so it never looks edited.
        if asksFirst { try container.encode(true, forKey: .asksFirst) }
        try extras.encode(to: encoder)
    }
}

/// One action on one target. The target is a `HomeTarget.key` (device, light
/// group or room), so a step survives renames; it is looked up when it runs.
struct MobileSceneStep: Codable, Identifiable, Equatable {
    var id: UUID
    var targetKey: String
    var action: MobileSceneAction

    init(id: UUID = UUID(), targetKey: String, action: MobileSceneAction) {
        self.id = id
        self.targetKey = targetKey
        self.action = action
    }

    /// A pause step: no target, only the action.
    init(id: UUID = UUID(), waitSeconds: Int) {
        self.init(id: id, targetKey: "", action: .wait(seconds: waitSeconds))
    }

    var isWait: Bool {
        if case .wait = action { return true }
        return false
    }

    private enum Keys: String, CodingKey { case id, targetKey, action }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        targetKey = (try? container.decodeIfPresent(String.self, forKey: .targetKey)) ?? ""
        action = (try? container.decodeIfPresent(MobileSceneAction.self, forKey: .action)) ?? .blank
    }
}

/// The `scenes` section of the bundled plist: the numbers behind a "Wait" step.
struct SceneSettings: Decodable, Equatable, Sendable {
    /// Seconds a freshly added wait starts with.
    let defaultWaitSeconds: Int
    /// The longest wait; a saved or edited value above it is held to it.
    let maxWaitSeconds: Int
    /// How many seconds one tap of the editor's stepper moves a wait.
    let waitStepSeconds: Int

    func validate() throws {
        guard waitStepSeconds > 0 else { throw AppConfig.Failure.invalid(CodingKeys.waitStepSeconds.rawValue) }
        guard maxWaitSeconds > 0 else { throw AppConfig.Failure.invalid(CodingKeys.maxWaitSeconds.rawValue) }
        guard defaultWaitSeconds > 0, defaultWaitSeconds <= maxWaitSeconds else {
            throw AppConfig.Failure.invalid(CodingKeys.defaultWaitSeconds.rawValue)
        }
    }

    /// A wait length held between one second and the maximum.
    func clampedWait(_ seconds: Int) -> Int {
        min(max(seconds, 1), maxWaitSeconds)
    }

    private enum CodingKeys: String, CodingKey { case defaultWaitSeconds, maxWaitSeconds, waitStepSeconds }
}

/// What a step does to its target.
enum MobileSceneAction: Codable, Equatable {
    /// On or off, for anything switchable (a room switches everything in it).
    case power(Bool)
    /// A Tuya device's writable datapoint, with the raw value to publish.
    case datapoint(dpId: String, value: TuyaJSON)
    /// A light group's brightness, white temperature or colour.
    case light(LightLook)
    /// A speaker's source, by its wire value ("analog").
    case input(String)
    /// A speaker's volume, on its own scale.
    case volume(Int)
    /// A speaker muted (true) or unmuted.
    case mute(Bool)
    /// A pause before the next step. Belongs to no target: its step's `targetKey` is empty.
    case wait(seconds: Int)
    /// Written by another or a newer app, or damaged. Never run; the JSON is kept as it came, so
    /// saving the scene here does not take the step away from the app that can run it.
    case unsupported(SyncJSON)

    /// No action at all.
    static let blank = MobileSceneAction.unsupported(.object([:]))

    private enum Keys: String, CodingKey { case kind, on, dpId, value, look, seconds, input, level }

    init(from decoder: Decoder) throws {
        let raw = try SyncJSON(from: decoder)
        guard let container = try? decoder.container(keyedBy: Keys.self) else { self = .unsupported(raw); return }
        func read<Value: Decodable>(_ type: Value.Type, _ key: Keys) -> Value? {
            (try? container.decodeIfPresent(type, forKey: key)).flatMap { $0 }
        }
        let known: MobileSceneAction?
        switch read(String.self, .kind).flatMap(SharedSceneKind.init) {
        case .power: known = read(Bool.self, .on).map(MobileSceneAction.power)
        case .datapoint:
            if let dpId = read(String.self, .dpId), let value = read(TuyaJSON.self, .value) {
                known = .datapoint(dpId: dpId, value: value)
            } else { known = nil }
        case .light: known = read(LightLook.self, .look).map(MobileSceneAction.light)
        case .input: known = read(String.self, .input).map(MobileSceneAction.input)
        case .volume: known = read(Int.self, .level).map(MobileSceneAction.volume)
        case .mute: known = read(Bool.self, .on).map(MobileSceneAction.mute)
        case .wait: known = read(Int.self, .seconds).map { MobileSceneAction.wait(seconds: $0) }
        case .mac, nil: known = nil
        }
        self = known ?? .unsupported(raw)
    }

    func encode(to encoder: Encoder) throws {
        if case .unsupported(let raw) = self { return try raw.encode(to: encoder) }
        var container = encoder.container(keyedBy: Keys.self)
        func name(_ kind: SharedSceneKind) throws { try container.encode(kind.rawValue, forKey: .kind) }
        switch self {
        case .power(let on):
            try name(.power)
            try container.encode(on, forKey: .on)
        case .datapoint(let dpId, let value):
            try name(.datapoint)
            try container.encode(dpId, forKey: .dpId)
            try container.encode(value, forKey: .value)
        case .light(let look):
            try name(.light)
            try container.encode(look, forKey: .look)
        case .input(let input):
            try name(.input)
            try container.encode(input, forKey: .input)
        case .volume(let level):
            try name(.volume)
            try container.encode(level, forKey: .level)
        case .mute(let muted):
            try name(.mute)
            try container.encode(muted, forKey: .on)
        case .wait(let seconds):
            try name(.wait)
            try container.encode(seconds, forKey: .seconds)
        case .unsupported:
            break
        }
    }
}

/// How a light group should look. Brightness and white temperature are
/// percents (`BriturnControlRange.percent`); the colour is "#RRGGBB".
enum LightLook: Codable, Equatable {
    case brightness(Int)
    case white(cct: Int, brightness: Int)
    case colour(hex: String, brightness: Int)

    private enum Keys: String, CodingKey { case kind, brightness, cct, hex }
    private enum Kind: String { case brightness, white, colour }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        func number(_ key: Keys) -> Int {
            ((try? container.decodeIfPresent(Int.self, forKey: key)).flatMap { $0 } ?? BriturnControlRange.percent.upperBound)
        }
        let kind = (try? container.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0 }.flatMap(Kind.init)
        switch kind {
        case .brightness: self = .brightness(number(.brightness))
        case .white: self = .white(cct: number(.cct), brightness: number(.brightness))
        case .colour:
            let hex = (try? container.decodeIfPresent(String.self, forKey: .hex)).flatMap { $0 }
            guard let hex = hex, BriturnColour.parse(hex) != nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "colour"))
            }
            self = .colour(hex: hex, brightness: number(.brightness))
        case nil:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "light look"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .brightness(let level):
            try container.encode(Kind.brightness.rawValue, forKey: .kind)
            try container.encode(level, forKey: .brightness)
        case .white(let cct, let level):
            try container.encode(Kind.white.rawValue, forKey: .kind)
            try container.encode(cct, forKey: .cct)
            try container.encode(level, forKey: .brightness)
        case .colour(let hex, let level):
            try container.encode(Kind.colour.rawValue, forKey: .kind)
            try container.encode(hex, forKey: .hex)
            try container.encode(level, forKey: .brightness)
        }
    }

    /// The request the shared light path takes, with levels held to the percent range.
    var request: HomeToolbox.LightRequest {
        func held(_ level: Int) -> Int {
            min(max(level, BriturnControlRange.percent.lowerBound), BriturnControlRange.percent.upperBound)
        }
        switch self {
        case .brightness(let level):
            return HomeToolbox.LightRequest(brightness: held(level))
        case .white(let cct, let level):
            return HomeToolbox.LightRequest(brightness: held(level), whiteTemperature: held(cct))
        case .colour(let hex, let level):
            return HomeToolbox.LightRequest(brightness: held(level), colour: BriturnColour.parse(hex))
        }
    }
}

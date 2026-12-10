import BriturnCloud
import Foundation
import TuyaCloud

/// A named list of steps the user runs with one tap (or by voice). Stored as
/// JSON, so decoding is forgiving: a missing field takes a default and a step
/// it cannot read is dropped instead of emptying every scene.
struct MobileScene: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var steps: [MobileSceneStep]

    init(id: UUID = UUID(), name: String = "", steps: [MobileSceneStep] = []) {
        self.id = id
        self.name = name
        self.steps = steps
    }

    /// The trimmed name, or "Untitled scene" while it is empty.
    var displayName: String {
        let trimmed = name.trimmed
        return trimmed.isEmpty ? String(localized: "scene.untitled") : trimmed
    }

    private enum Keys: String, CodingKey { case id, name, steps }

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

    private enum Keys: String, CodingKey { case id, targetKey, action }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        targetKey = (try? container.decodeIfPresent(String.self, forKey: .targetKey)) ?? ""
        action = (try? container.decodeIfPresent(MobileSceneAction.self, forKey: .action)) ?? .unsupported
    }
}

/// What a step does to its target.
enum MobileSceneAction: Codable, Equatable {
    /// On or off, for anything switchable (a room switches everything in it).
    case power(Bool)
    /// A Tuya device's writable datapoint, with the raw value to publish.
    case datapoint(dpId: String, value: TuyaJSON)
    /// A light group's brightness, white temperature or colour.
    case light(LightLook)
    /// Written by a newer app, or damaged: kept so the user can delete it, never run.
    case unsupported

    private enum Keys: String, CodingKey { case kind, on, dpId, value, look }
    private enum Kind: String { case power, datapoint, light }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let kind = (try? container.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0 }.flatMap(Kind.init)
        switch kind {
        case .power:
            let on = (try? container.decodeIfPresent(Bool.self, forKey: .on)).flatMap { $0 }
            self = on.map(MobileSceneAction.power) ?? .unsupported
        case .datapoint:
            let dpId = (try? container.decodeIfPresent(String.self, forKey: .dpId)).flatMap { $0 }
            let value = (try? container.decodeIfPresent(TuyaJSON.self, forKey: .value)).flatMap { $0 }
            if let dpId = dpId, let value = value { self = .datapoint(dpId: dpId, value: value) } else { self = .unsupported }
        case .light:
            let look = (try? container.decodeIfPresent(LightLook.self, forKey: .look)).flatMap { $0 }
            self = look.map(MobileSceneAction.light) ?? .unsupported
        case nil:
            self = .unsupported
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .power(let on):
            try container.encode(Kind.power.rawValue, forKey: .kind)
            try container.encode(on, forKey: .on)
        case .datapoint(let dpId, let value):
            try container.encode(Kind.datapoint.rawValue, forKey: .kind)
            try container.encode(dpId, forKey: .dpId)
            try container.encode(value, forKey: .value)
        case .light(let look):
            try container.encode(Kind.light.rawValue, forKey: .kind)
            try container.encode(look, forKey: .look)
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

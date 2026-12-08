import Foundation
import HomeAgent

/// The control tools: describe a target's controls, set one datapoint, set a
/// light's brightness / white temperature / colour. Descriptions come from
/// the config, like the power tool's; the code holds only names and shapes.
private func property(_ type: String, _ tool: String, _ argument: String, _ voice: VoiceConfig) -> JSONValue {
    .object(["type": .string(type), "description": .string(voice.description(tool + "." + argument))])
}

private func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
    .object(["type": .string("object"), "properties": .object(properties), "required": .array(required.map(JSONValue.string))])
}

final class DescribeControlsTool: AgentTool, @unchecked Sendable {
    static let targetKey = "target"

    let name = HomeAgentTools.describeControls
    let description: String
    let parameters: JSONValue
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.describeControls)
        parameters = schema([Self.targetKey: property("string", HomeAgentTools.describeControls, Self.targetKey, voice)],
                            required: [Self.targetKey])
    }

    func run(arguments: [String: JSONValue]) async throws -> String {
        guard let target = arguments[Self.targetKey]?.stringValue else { throw ToolArgumentError.missing(Self.targetKey) }
        return await toolbox.describeControls(name: target)
    }
}

final class SetControlTool: AgentTool, @unchecked Sendable {
    static let targetKey = "target"
    static let controlKey = "control"
    static let valueKey = "value"

    let name = HomeAgentTools.setControl
    let description: String
    let parameters: JSONValue
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.setControl)
        // The value is a bool, an option or a number; one string-typed field
        // carries all three (every engine's schema supports a single type).
        parameters = schema([Self.targetKey: property("string", HomeAgentTools.setControl, Self.targetKey, voice),
                             Self.controlKey: property("string", HomeAgentTools.setControl, Self.controlKey, voice),
                             Self.valueKey: property("string", HomeAgentTools.setControl, Self.valueKey, voice)],
                            required: [Self.targetKey, Self.controlKey, Self.valueKey])
    }

    func run(arguments: [String: JSONValue]) async throws -> String {
        guard let target = arguments[Self.targetKey]?.stringValue, let control = arguments[Self.controlKey]?.stringValue,
              let value = arguments[Self.valueKey], value != .null else {
            throw ToolArgumentError.missing([Self.targetKey, Self.controlKey, Self.valueKey].joined(separator: ", "))
        }
        return await toolbox.setControl(name: target, control: control, value: value)
    }
}

final class SetLightTool: AgentTool, @unchecked Sendable {
    static let targetKey = "target"
    static let brightnessKey = "brightness"
    static let whiteKey = "white_temperature"
    static let colourKey = "color"

    let name = HomeAgentTools.setLight
    let description: String
    let parameters: JSONValue
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.setLight)
        parameters = schema([Self.targetKey: property("string", HomeAgentTools.setLight, Self.targetKey, voice),
                             Self.brightnessKey: property("number", HomeAgentTools.setLight, Self.brightnessKey, voice),
                             Self.whiteKey: property("number", HomeAgentTools.setLight, Self.whiteKey, voice),
                             Self.colourKey: property("string", HomeAgentTools.setLight, Self.colourKey, voice)],
                            required: [Self.targetKey])
    }

    func run(arguments: [String: JSONValue]) async throws -> String {
        guard let target = arguments[Self.targetKey]?.stringValue else { throw ToolArgumentError.missing(Self.targetKey) }
        return await toolbox.setLight(name: target, brightness: arguments[Self.brightnessKey],
                                      whiteTemperature: arguments[Self.whiteKey], colour: arguments[Self.colourKey])
    }
}

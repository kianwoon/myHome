import Foundation
import HomeAgent

/// The tools the agent gets (the control tools are in HomeAgentControlTools.swift). Each is a thin shell: name, config-supplied
/// description, schema, and a hop to the main actor where `HomeToolbox` works.
enum HomeAgentTools {
    /// Tool names (the protocol the model sees; their wording is the config's).
    static let listRooms = "list_rooms"
    static let listDevices = "list_devices"
    static let setPower = "set_power"
    static let describeControls = "describe_controls"
    static let setControl = "set_control"
    static let setLight = "set_light"

    @MainActor
    static func make(context: HomeContext, voice: VoiceConfig, log: HomeActionLog? = nil) -> [AgentTool] {
        let toolbox = HomeToolbox(context: context, log: log)
        return [ListRoomsTool(toolbox: toolbox, voice: voice),
                ListDevicesTool(toolbox: toolbox, voice: voice),
                SetPowerTool(toolbox: toolbox, voice: voice),
                DescribeControlsTool(toolbox: toolbox, voice: voice),
                SetControlTool(toolbox: toolbox, voice: voice),
                SetLightTool(toolbox: toolbox, voice: voice)]
    }
}

private let noArguments: JSONValue = .object(["type": .string("object"), "properties": .object([:])])

private final class ListRoomsTool: AgentTool, @unchecked Sendable {
    let name = HomeAgentTools.listRooms
    let description: String
    let parameters = noArguments
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.listRooms)
    }

    func run(arguments: [String: JSONValue]) async throws -> String { await toolbox.listRooms() }
}

private final class ListDevicesTool: AgentTool, @unchecked Sendable {
    let name = HomeAgentTools.listDevices
    let description: String
    let parameters = noArguments
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.listDevices)
    }

    func run(arguments: [String: JSONValue]) async throws -> String { await toolbox.listDevices() }
}

private final class SetPowerTool: AgentTool, @unchecked Sendable {
    static let targetKey = "target"
    static let onKey = "on"

    let name = HomeAgentTools.setPower
    let description: String
    let parameters: JSONValue
    private let toolbox: HomeToolbox

    init(toolbox: HomeToolbox, voice: VoiceConfig) {
        self.toolbox = toolbox
        description = voice.description(HomeAgentTools.setPower)
        parameters = .object([
            "type": .string("object"),
            "properties": .object([
                Self.targetKey: .object(["type": .string("string"),
                                         "description": .string(voice.description(HomeAgentTools.setPower + "." + Self.targetKey))]),
                Self.onKey: .object(["type": .string("boolean"),
                                     "description": .string(voice.description(HomeAgentTools.setPower + "." + Self.onKey))])]),
            "required": .array([.string(Self.targetKey), .string(Self.onKey)])])
    }

    func run(arguments: [String: JSONValue]) async throws -> String {
        guard let target = arguments[Self.targetKey]?.stringValue, let on = arguments[Self.onKey]?.boolValue else {
            throw ToolArgumentError.missing(Self.targetKey + ", " + Self.onKey)
        }
        return await toolbox.setPowerResult(name: target, on: on)
    }
}

/// A tool call without its required arguments; reported to the model as a failed call.
enum ToolArgumentError: Error, LocalizedError {
    case missing(String)
    var errorDescription: String? {
        switch self { case .missing(let names): return "missing arguments: " + names }
    }
}

// AgentTool → FoundationModels `Tool`. The tool's JSON-schema parameters are
// converted to a DynamicGenerationSchema (object / string / enum / integer /
// number / boolean / array); a shape that cannot be expressed fails with a
// typed error rather than being silently dropped. Arguments arrive as
// GeneratedContent and go to the shared executor as JSONValue.
import Foundation
#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26, macOS 26, *)
struct AppleToolBridge: Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let name: String
    let description: String
    let parameters: GenerationSchema
    private let executor: AgentToolExecutor

    init(definition: AgentToolDefinition, executor: AgentToolExecutor) throws {
        self.name = definition.name
        self.description = definition.description
        self.executor = executor
        do {
            let root = try AppleSchemaConverter.node(definition.parameters, name: definition.name, description: definition.description)
            self.parameters = try GenerationSchema(root: root, dependencies: [])
        } catch {
            throw HomeAgentError.toolSchemaUnsupported(tool: definition.name)
        }
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let parsed = JSONValue.parse(arguments.jsonString)?.objectValue ?? [:]
        let call = AgentToolCall(id: UUID().uuidString, name: name, arguments: parsed)
        return await executor.execute(call).content
    }
}

@available(iOS 26, macOS 26, *)
enum AppleSchemaConverter {
    struct Unsupported: Error {}

    static func node(_ schema: JSONValue, name: String, description: String?) throws -> DynamicGenerationSchema {
        guard let object = schema.objectValue else { throw Unsupported() }
        if let choices = object["enum"]?.arrayValue {
            let strings = choices.compactMap(\.stringValue)
            guard strings.count == choices.count, !strings.isEmpty else { throw Unsupported() }
            return DynamicGenerationSchema(name: name, description: description, anyOf: strings)
        }
        let type = object["type"]?.stringValue ?? (object["properties"] != nil ? "object" : nil)
        switch type {
        case "string": return DynamicGenerationSchema(type: String.self)
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        case "array":
            guard let items = object["items"] else { throw Unsupported() }
            return DynamicGenerationSchema(arrayOf: try node(items, name: name + "Item", description: nil))
        case "object":
            let required = Set((object["required"]?.arrayValue ?? []).compactMap(\.stringValue))
            let properties = try (object["properties"]?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { key, value in
                DynamicGenerationSchema.Property(name: key, description: value.objectValue?["description"]?.stringValue,
                                                 schema: try node(value, name: name + key, description: value.objectValue?["description"]?.stringValue),
                                                 isOptional: !required.contains(key))
            }
            return DynamicGenerationSchema(name: name, description: description, properties: properties)
        default:
            throw Unsupported()
        }
    }
}

#endif

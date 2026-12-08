import Foundation

/// One datapoint's declared capability, IoT Core specification shape.
public struct TuyaDPSpec: Sendable, Codable, Equatable {
    public var code: String
    /// "Boolean", "Enum", "Value", "String", "Bitmap", "Raw" (or the raw type).
    public var type: String
    /// Enum: {"range": [...]}; Value: any of min/max/scale/step/unit.
    public var values: TuyaJSON
    /// The schema's access mode as the cloud reports it ("rw", "ro", "wr"); nil when it did not say.
    public var access: String?
    /// The schema's human name for the dp ("name"), when it carries one.
    public var name: String?

    /// Writable unless the schema says it is read-only (no "w" in a stated mode).
    public var isWritable: Bool { access.map { $0.lowercased().contains("w") } ?? true }
}

/// A product's schema: specs by dp id plus the code -> dp id index.
public struct TuyaProductSpec: Sendable, Codable, Equatable {
    public var spec: [String: TuyaDPSpec]
    public var codes: [String: String]

    private static let typeNames: [String: String] = [
        "bool": "Boolean", "enum": "Enum", "value": "Value",
        "string": "String", "bitmap": "Bitmap", "raw": "Raw"
    ]
    private static let valueKeys = ["min", "max", "scale", "step", "unit"]

    /// App product schema -> specs. Entries without a dp id or code are skipped.
    static func normalise(_ schema: [TuyaJSON]) -> TuyaProductSpec {
        var spec: [String: TuyaDPSpec] = [:]
        var codes: [String: String] = [:]
        for entry in schema {
            guard let object = entry.objectValue, let dpId = object["id"], !dpId.isNull,
                  let dpKey = dpId.pythonString,
                  let code = object["code"]?.stringValue, !code.isEmpty else { continue }
            let property = object["property"]?.objectValue ?? TuyaJSONObject()
            let rawType = TuyaTimerEntry.text(property["type"]).lowercased()
            var values = TuyaJSONObject()
            if rawType == "enum" {
                let range = property["range"]
                values["range"] = .array(range?.isTruthy == true ? range?.arrayValue ?? [] : [])
            } else if rawType == "value" {
                for key in valueKeys {
                    if let value = property[key] { values[key] = value }
                }
            }
            spec[dpKey] = TuyaDPSpec(
                code: code,
                type: typeNames[rawType] ?? (object["type"]?.pythonString ?? ""),
                values: .object(values),
                access: object["mode"]?.stringValue,
                name: TuyaDPSpec.cleanName(object["name"]?.stringValue))
            codes[code] = dpKey
        }
        return TuyaProductSpec(spec: spec, codes: codes)
    }
}

extension TuyaCloudClient {
    /// Capability specs for several products in one call, keyed by product id.
    public func productSpecs(productIds: [String]) async throws -> [String: TuyaProductSpec] {
        var unique: [String] = []
        for productId in productIds where !productId.isEmpty && !unique.contains(productId) {
            unique.append(productId)
        }
        guard !unique.isEmpty else { return [:] }
        let requested = TuyaJSON.array(unique.map { productId in
            .object(TuyaJSONObject([("pid", .string(productId)), ("ver", .string(Self.schemaVersion))]))
        })
        let result = try await deviceCall(TuyaCall(
            "thing.m.device.ref.info.list", version: Self.productInfoVersion,
            payload: ["productIds": .string(requested.compactString()), "zigbeeGroup": true]))
        var specs: [String: TuyaProductSpec] = [:]
        for product in result.arrayValue ?? [] {
            guard let object = product.objectValue,
                  let productId = object["id"]?.stringValue,
                  var raw = object["schemaInfo"]?.objectValue?["schema"] else { continue }
            if case .string(let encoded) = raw {
                guard let parsed = try? TuyaJSON.parse(encoded) else { continue }
                raw = parsed
            }
            guard let schema = raw.arrayValue else { continue }
            specs[productId] = TuyaProductSpec.normalise(schema)
        }
        return specs
    }

    static let productInfoVersion = "6.1"
    /// Schema revision requested per product.
    static let schemaVersion = "1.0.0"
}

import Foundation

// Maps a cloud-side data point (dp id as text, a JSON scalar, and the product spec's type
// name) to a wire data point. Pure. The type must come from the product spec: JSON cannot
// tell a value from an enum, and guessing would write the wrong wire type to the device.

/// A JSON scalar as the cloud models carry it (the host converts its own JSON type).
public enum TuyaBLECloudScalar: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
}

public enum TuyaBLECloudDP {
    /// The wire data point for `dpId` = `scalar`, or nil when it cannot be mapped faithfully:
    /// no spec type, a bitmap or raw dp, a non-numeric dp id, an enum label outside `enumRange`,
    /// or a value of the wrong kind. Callers then use their cloud path.
    ///
    /// `specType` is the spec's type name, case-insensitive ("Boolean", "Enum", "Value",
    /// "String"). An enum is sent as its index in `enumRange`, the way the device numbers it.
    public static func dataPoint(dpId: String, scalar: TuyaBLECloudScalar, specType: String?,
                                 enumRange: [String]) -> TuyaBLEDataPoint? {
        guard let id = UInt8(dpId), let specType else { return nil }
        switch (specType.lowercased(), scalar) {
        case ("boolean", .bool(let flag)), ("bool", .bool(let flag)):
            return TuyaBLEDataPoint(id: id, value: .bool(flag))
        case ("value", .int(let number)):
            return value(id, number)
        case ("value", .double(let number)):
            guard number.isFinite, number == number.rounded(), abs(number) <= Double(Int32.max) else { return nil }
            return value(id, Int(number))
        case ("enum", .string(let label)):
            guard let index = enumRange.firstIndex(of: label) else { return nil }
            return TuyaBLEDataPoint(id: id, value: .enum(index))
        case ("string", .string(let text)):
            return TuyaBLEDataPoint(id: id, value: .string(text))
        default:
            return nil
        }
    }

    /// The cloud-side scalar for a value the device reported, or nil when it cannot be read
    /// faithfully: no spec type, a raw or bitmap dp, an enum index outside `enumRange`, or a
    /// wire type that does not match the spec. The reverse of `dataPoint`.
    public static func scalar(_ value: TuyaBLEDPValue, specType: String?, enumRange: [String]) -> TuyaBLECloudScalar? {
        guard let specType else { return nil }
        switch (specType.lowercased(), value) {
        case ("boolean", .bool(let flag)), ("bool", .bool(let flag)):
            return .bool(flag)
        case ("value", .value(let number)):
            return .int(number)
        case ("enum", .enum(let index)):
            return enumRange.indices.contains(index) ? .string(enumRange[index]) : nil
        case ("string", .string(let text)):
            return .string(text)
        default:
            return nil
        }
    }

    private static func value(_ id: UInt8, _ number: Int) -> TuyaBLEDataPoint? {
        guard number >= Int(Int32.min), number <= Int(Int32.max) else { return nil }
        return TuyaBLEDataPoint(id: id, value: .value(number))
    }
}

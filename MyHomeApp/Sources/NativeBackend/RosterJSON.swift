import Foundation
import TuyaCloud

/// Python `json.dump(value, handle, indent=2)` for TuyaJSON, which is how
/// bridge.py apply_to_disk writes devices.json: two-space indent, one item per
/// line, ": " after keys, "{}" / "[]" for empty containers, and ensure_ascii
/// escapes. Scalars reuse TuyaJSON's compact writer (the same escapes as
/// json.dumps).
enum RosterJSON {
    static func pretty(_ value: TuyaJSON, indentUnit: String = "  ") -> String {
        var output = ""
        write(value, level: 0, indentUnit: indentUnit, to: &output)
        return output
    }

    private static func write(_ value: TuyaJSON, level: Int, indentUnit: String, to output: inout String) {
        switch value {
        case .array(let items):
            guard !items.isEmpty else { output += "[]"; return }
            let inner = String(repeating: indentUnit, count: level + 1)
            output += "[\n"
            for (index, item) in items.enumerated() {
                output += inner
                write(item, level: level + 1, indentUnit: indentUnit, to: &output)
                output += index == items.count - 1 ? "\n" : ",\n"
            }
            output += String(repeating: indentUnit, count: level) + "]"
        case .object(let object):
            guard !object.isEmpty else { output += "{}"; return }
            let inner = String(repeating: indentUnit, count: level + 1)
            output += "{\n"
            for (index, member) in object.members.enumerated() {
                output += inner + TuyaJSON.string(member.key).compactString() + ": "
                write(member.value, level: level + 1, indentUnit: indentUnit, to: &output)
                output += index == object.count - 1 ? "\n" : ",\n"
            }
            output += String(repeating: indentUnit, count: level) + "}"
        default:
            output += value.compactString()
        }
    }
}

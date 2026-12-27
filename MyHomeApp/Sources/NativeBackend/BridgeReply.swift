import Foundation
import TuyaCloud

/// Reply construction. `ok` replies lead with `"ok": true`, failures with
/// `"ok": false` then `"error"`, matching bridge.py's dict order.
enum Reply {
    static func ok(_ pairs: [(String, TuyaJSON)] = []) -> TuyaJSONObject {
        TuyaJSONObject([("ok", .bool(true))] + pairs)
    }

    static func failure(_ error: String, _ pairs: [(String, TuyaJSON)] = []) -> TuyaJSONObject {
        TuyaJSONObject([("ok", .bool(false)), ("error", .string(error))] + pairs)
    }

    /// A failure that carries the sign-in hint (key `appapi`) when there is one.
    static func failure(_ error: String, hint: String?, _ pairs: [(String, TuyaJSON)] = []) -> TuyaJSONObject {
        failure(error, (hint.map { [("appapi", .string($0))] } ?? []) + pairs)
    }

    static func isOK(_ reply: TuyaJSONObject) -> Bool { reply["ok"] == .bool(true) }
}

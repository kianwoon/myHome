// Mac glue for the HomeAgent module: re-exports it (the transport protocol,
// message/tool types, JSONValue and the OpenAI mapping now live there, shared
// with the iOS app) so existing Mac call sites keep compiling, and keeps the
// device-vocabulary boolean reading that needs DPSValue.
@_exported import HomeAgent
import Foundation

extension JSONValue {
    /// Boolean reading with the device vocabulary DPSValue accepts for strings.
    var looseBool: Bool? {
        if case .string(let string) = self { return DPSValue.string(string).boolValue }
        return boolValue
    }
}

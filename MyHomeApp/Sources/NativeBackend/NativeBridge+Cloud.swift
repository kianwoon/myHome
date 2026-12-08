import Foundation
import TuyaCloud

/// How one App API call ended. A failure carries the server's code (or the
/// bridge's own text) and the sign-in hint when the account has no session.
enum CloudOutcome<Value> {
    case value(Value)
    case failed(code: String, hint: String?)
}

extension NativeBridge {
    /// Runs one App API operation with no IoT Core path: the commands bridge.py
    /// answers from the App API alone (dplast, sign-in). Every other cloud call
    /// goes through `remote`. A missing account or a failed call is the end of
    /// the road, reported with the hint the UI can act on.
    func cloud<Value>(request: TuyaJSONObject? = nil,
                      _ operation: (CloudAccount) async throws -> Value) async -> CloudOutcome<Value> {
        guard let account = await appAPI.account(request: request) else {
            return .failed(code: texts(.appAPINotConfigured), hint: nil)
        }
        do {
            return .value(try await operation(account))
        } catch {
            return .failed(code: Self.code(of: error), hint: appAPI.needsSignIn ? texts(.signinRequired) : nil)
        }
    }

    /// The server code of a failed call; only its type name for anything else.
    /// Never the request, a key or a session.
    static func code(of error: Error) -> String {
        if let failure = error as? TuyaCloudError { return failure.code }
        if let miss = error as? RemoteMiss { return miss.text }
        return String(describing: type(of: error))
    }

    /// The hint for a failure reply: set when an account exists without a session.
    var signinHint: String? { appAPI.needsSignIn ? texts(.signinRequired) : nil }
}

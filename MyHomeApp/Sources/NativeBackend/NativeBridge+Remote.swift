import Foundation
import TuyaCloud
import TuyaOpenAPI

/// How one IoT Core attempt ended: its value, or why it did not answer.
enum IoTAttempt<Value> {
    case value(Value)
    case failure(IoTFailure)
}

/// Why no cloud path answered (bridge.py `_remote_call`'s `failure`).
struct RemoteFailure {
    enum Cause {
        /// `make_cloud()` raised before any call: no usable IoT Core credentials.
        /// bridge.py never tries the App API then; neither does this.
        case noIoT(String)
        /// IoT Core failed (and the App API was not tried, or failed too).
        case iot(IoTFailure)
        /// The App API was the primary and its own error is the one to show.
        case appAPI(String)
    }

    var cause: Cause
    /// "signin_required": set only when IoT Core failed remotely and an account has no session.
    var hint: String?
    /// At least one path got no answer, so trying again soon may help.
    var unreached = false
}

/// An App API path that did not answer: the server's code, or the bridge's own text.
struct RemoteMiss: Error {
    let text: String
    /// The request got no answer, as opposed to a refusal.
    let unreached: Bool

    init(_ text: String, unreached: Bool = false) {
        self.text = text
        self.unreached = unreached
    }
}

/// A cloud answer with the path that gave it (`source` / `via` of a reply).
enum RemoteOutcome<Value> {
    case value(Value, via: String)
    case failed(RemoteFailure)
}

extension NativeBridge {
    /// `via` / `source` of an answer from the Smart Life App API.
    static let appAPISource = "appapi"
    /// `via` / `source` of an answer from Tuya IoT Core.
    static let iotSource = "cloud"

    /// bridge.py `_remote_call`, the one dispatch for every cloud call: the App
    /// API first when an account is configured AND has a live session; otherwise
    /// IoT Core first, and a remote IoT failure retries the App API once. An
    /// account without a session keeps the IoT error and gains the sign-in hint;
    /// when the App API was the primary, its own error is the one returned. A
    /// failure that is a local configuration problem is never retried.
    func remote<Value>(iot primary: (TuyaOpenAPIClient) async -> IoTAttempt<Value>,
                       appAPI translate: (CloudAccount) async throws -> Value) async -> RemoteOutcome<Value> {
        guard let client = iot.client() else {
            return .failed(RemoteFailure(cause: .noIoT(texts(.iotNotConfigured)), hint: nil))
        }
        let appFirst = appAPI.isConfigured && appAPI.isSessionReady
        var appError: RemoteMiss?
        if appFirst {
            switch await appAttempt(translate) {
            case .success(let value): return .value(value, via: Self.appAPISource)
            case .failure(let miss): appError = miss
            }
        }
        switch await primary(client) {
        case .value(let value):
            return .value(value, via: Self.iotSource)
        case .failure(let failure):
            var unreached = failure.isUnreached || appError?.unreached == true
            if failure.allowsAppAPI {
                switch await appAttempt(translate) {
                case .success(let value): return .value(value, via: Self.appAPISource)
                case .failure(let miss):
                    unreached = unreached || miss.unreached
                    if appFirst { appError = miss }
                }
            }
            if let miss = appError {
                return .failed(RemoteFailure(cause: .appAPI(miss.text), hint: nil, unreached: unreached))
            }
            let hint = failure.allowsAppAPI ? signinHint : nil
            return .failed(RemoteFailure(cause: .iot(failure), hint: hint, unreached: unreached))
        }
    }

    private func appAttempt<Value>(_ operation: (CloudAccount) async throws -> Value) async -> Result<Value, RemoteMiss> {
        guard let account = await appAPI.account() else { return .failure(RemoteMiss(texts(.appAPINotConfigured))) }
        do { return .success(try await operation(account)) } catch {
            return .failure(RemoteMiss(Self.code(of: error), unreached: (error as? TuyaCloudError)?.isUnreached == true))
        }
    }

    /// An IoT Core call that threw: the failure the dispatcher reasons about.
    func iotFailure<Value>(_ error: Error, wrapped: Bool = false) -> IoTAttempt<Value> {
        .failure(IoTFailure.classify(error, wrapped: wrapped, unconfigured: texts(.iotNotConfigured)))
    }

    /// bridge.py `_cloud_failure`: the uniform failure reply of a cloud path. A
    /// configured account with no session also gets the sign-in hint.
    func cloudFailureReply(_ detail: String, hint: String? = nil, unreached: Bool = false) -> TuyaJSONObject {
        var extra: [(String, TuyaJSON)] = [(Self.cloudCapableKey, .bool(true))] + Self.unreachedPairs(unreached)
        if let hint = hint ?? signinHint { extra.append((Self.hintKey, .string(hint))) }
        return Reply.failure(texts(.cloudRequestFailed) + detail, extra)
    }

    /// The reply key that tells the UI the bridge can reach the cloud at all.
    static let cloudCapableKey = "cloud_capable"
    static let hintKey = "appapi"
    /// Present (true) in a cloudsync or cloudstatus failure when the cloud gave no answer, so trying again soon may help.
    public static let unreachedKey = "unreached"

    static func unreachedPairs(_ unreached: Bool) -> [(String, TuyaJSON)] {
        unreached ? [(unreachedKey, .bool(true))] : []
    }
}

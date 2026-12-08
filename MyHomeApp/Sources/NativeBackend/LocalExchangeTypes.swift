import Foundation
import TuyaLocal

/// One device on the wire: what the exchange layer needs from TuyaLocalDevice,
/// so tests can substitute a fake and never open a socket.
public protocol LocalDeviceTransport: Sendable {
    func status() async throws -> [String: TuyaLocalValue]
    /// The dps the device echoed, or nil when it only acknowledged.
    func set(dps: [String: TuyaLocalValue]) async throws -> [String: TuyaLocalValue]?
}

extension TuyaLocalDevice: LocalDeviceTransport {}

/// Everything needed to open one device. The key is a secret: this type has no
/// Codable, and its description, debug description and mirror (what `print`,
/// `dump` and string interpolation read) leave the key out.
public struct LocalTarget: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: String
    public let ip: String
    public let key: String
    public let version: TuyaLocalVersion

    public init(id: String, ip: String, key: String, version: TuyaLocalVersion) {
        self.id = id
        self.ip = ip
        self.key = key
        self.version = version
    }

    public var description: String { "LocalTarget(id: \(id), ip: \(ip), version: \(version.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "ip": ip, "version": version.rawValue], displayStyle: .struct)
    }
}

/// Builds the transport for a target; production wraps `TuyaLocalDevice`.
public typealias LocalDeviceFactory = @Sendable (LocalTarget) -> LocalDeviceTransport

/// Why a device has no usable local path. Decided from the roster alone, before
/// any socket exists, so it never counts as a local failure (no 914 backoff).
public enum NoLocalPathReason: Error, Sendable, Equatable {
    case unknownDevice
    /// No ip in the roster (cloud-only device, or not yet discovered).
    case noAddress
    /// No local key in the roster; the bridge would have produced 914 here.
    case noKey
    /// The roster's version is not 3.4 / 3.5 (nil when it has none).
    case unsupportedVersion(String?)
}

public enum LocalStatusResult: Sendable, Equatable {
    case ok([String: TuyaLocalValue])
    case noLocalPath(NoLocalPathReason)
    case failed(TuyaLocalError)
}

/// A set that reached the device. `dps` is the device's echo or the readback;
/// nil with `confirmed == false` means the command went out but its effect is
/// unknown (a failed readback is not a failed set).
public struct LocalSetOutcome: Sendable, Equatable {
    public var dps: [String: TuyaLocalValue]?
    public var confirmed: Bool

    public init(dps: [String: TuyaLocalValue]?, confirmed: Bool) {
        self.dps = dps
        self.confirmed = confirmed
    }
}

public enum LocalSetResult: Sendable, Equatable {
    case ok(LocalSetOutcome)
    case noLocalPath(NoLocalPathReason)
    case failed(TuyaLocalError)
}

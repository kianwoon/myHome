import Foundation
import TuyaCloud

/// The slice of TuyaCloudClient the app uses, so view models can be tested
/// with a fake. TuyaCloudClient conforms as-is.
protocol CloudService: Sendable, TuyaActivationService {
    func login() async throws
    func sendEmailCode() async throws
    func login(withCode code: String) async throws
    func sessionState() async -> TuyaSessionState?
    @discardableResult func restoreSession(_ state: TuyaSessionState) async -> Bool
    func devices() async throws -> [TuyaDevice]
    func deviceOnline() async throws -> [String: Bool]
    /// The device list's view of every device in one call: online flag, last report time and the
    /// values the cloud kept (the facts the reach model needs).
    func deviceListStates() async throws -> [String: TuyaCloudListState]
    func roomPlacements() async throws -> TuyaRoomPlacements
    func productSpecs(productIds: [String]) async throws -> [String: TuyaProductSpec]
    func deviceStatus(deviceId: String) async throws -> TuyaJSONObject
    func deviceSecKey(deviceId: String) async throws -> String?
    /// The owner's own datapoint names (dp id -> name) from the Tuya app; empty when none.
    func deviceDatapointNames(deviceId: String) async throws -> [String: String]
    func publishDPS(deviceId: String, dps: TuyaJSONObject) async throws
    func renameDevice(deviceId: String, name: String) async throws
    func rooms() async throws -> [TuyaRoom]
    func moveDevice(deviceId: String, toRoom roomId: Int) async throws
    /// "Connect to Wi-Fi" for a Bluetooth-bound device: the cloud's env secret and security config,
    /// the region value to send, and the device's `meta.wifiEnable` (nil = unknown).
    func wifiEnvSecket() async throws -> String
    func securityConfig(level: Int) async throws -> TuyaJSON
    func wifiEnabled(deviceId: String) async throws -> Bool?
    func wifiRegion() async -> String
    func timerList(deviceId: String, category: String?) async throws -> [TuyaTimerEntry]
    func timerAdd(deviceId: String, body: TuyaTimerBody) async throws -> String
    @discardableResult func timerUpdate(deviceId: String, groupId: String, category: String,
                                        body: TuyaTimerBody) async throws -> TuyaJSON
    @discardableResult func timerRemove(deviceId: String, category: String, groupId: String) async throws -> TuyaJSON
    @discardableResult func timerStatusUpdate(deviceId: String, groupId: String, category: String,
                                              enabled: Bool) async throws -> TuyaJSON
}

extension TuyaCloudClient: CloudService {}

extension CloudService {
    /// A service with no per-device names (test fakes) reports none.
    func deviceDatapointNames(deviceId: String) async throws -> [String: String] { [:] }

    /// A service that only knows the online flags (test fakes) reports no last report and no kept values.
    func deviceListStates() async throws -> [String: TuyaCloudListState] {
        try await deviceOnline().mapValues { TuyaCloudListState(online: $0, lastReport: nil, dps: [:]) }
    }
}

/// Builds a service for the given account; the real one wraps TuyaCloudClient.
typealias CloudServiceFactory = @Sendable (TuyaCloudConfig, TuyaCloudCredentials) throws -> CloudService

enum ErrorText {
    /// Only the TuyaCloudError code is ever shown or logged.
    static func code(_ error: Error) -> String {
        (error as? TuyaCloudError)?.code ?? "UNKNOWN"
    }

    static func isSession(_ error: Error) -> Bool {
        (error as? TuyaCloudError)?.isSession ?? false
    }
}

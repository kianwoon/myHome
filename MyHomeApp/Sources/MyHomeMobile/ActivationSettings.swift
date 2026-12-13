import Foundation
import TuyaBLE
import TuyaCloud

/// The `tuyaBLEActivation` plist dictionary: the cloud calls (`api`) and the Bluetooth side (`ble`)
/// of adding an unbound Tuya device over Bluetooth. Optional in the plist: without it the nearby
/// screen offers no "Add" button.
struct TuyaBLEActivationSettings: Decodable, Equatable, Sendable {
    let api: TuyaActivationAPIConfig
    let ble: TuyaBLEActivationConfig

    /// Throws the first unusable key.
    func validate() throws {
        try api.validate()
        try ble.validate()
    }
}

/// The `nearbyBluetooth` plist dictionary: how the "Nearby Bluetooth devices" screen paces itself.
/// Optional: without it the list publishes every advert, the stream is unbounded and "Copied" stays.
struct NearbyBluetoothSettings: Decodable, Equatable, Sendable {
    /// The list is republished at most this often (the last change is always shown).
    let publishIntervalSeconds: Double
    /// How long "Copied" stays on the button.
    let copiedResetSeconds: Double
    /// Adverts a slow screen may leave unread before the oldest are dropped.
    let advertBufferLimit: Int

    func validate() throws {
        guard publishIntervalSeconds > 0, publishIntervalSeconds.isFinite else {
            throw AppConfig.Failure.invalid(CodingKeys.publishIntervalSeconds.rawValue)
        }
        guard copiedResetSeconds > 0, copiedResetSeconds.isFinite else {
            throw AppConfig.Failure.invalid(CodingKeys.copiedResetSeconds.rawValue)
        }
        guard advertBufferLimit > 0 else { throw AppConfig.Failure.invalid(CodingKeys.advertBufferLimit.rawValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case publishIntervalSeconds, copiedResetSeconds, advertBufferLimit
    }
}

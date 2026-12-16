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

/// The `wifiConnect` plist dictionary: pacing of "Connect to Wi-Fi" for a Bluetooth-bound device.
/// Optional: without it the device page offers no such row.
struct WifiConnectSettings: Decodable, Equatable, Sendable {
    /// How often the cloud is asked whether the device came online after the send.
    let pollIntervalSeconds: Double
    /// How long that is kept up before the result is "Not connected"; the Bluetooth link is held as long.
    let timeoutSeconds: Double
    /// How many networks the device is asked to report in "Scan nearby Wi-Fi".
    let scanCount: Int
    /// How long that scan waits for the device's list.
    let scanTimeoutSeconds: Double
    /// Scan readings at or above this (dBm) show as "Strong".
    let signalStrongDbm: Int
    /// Readings at or above this (and below strong) show as "OK"; below it, "Weak – may not connect".
    let signalOkDbm: Int
    /// How many times Send and Scan try the Bluetooth connection when it times out before anything
    /// was sent (a device at the edge of Bluetooth range often needs a second try). Absent: one try.
    let connectAttempts: Int?
    /// How long the Bluetooth link stays open after the device took the network. 0 releases it at
    /// once (some devices join Wi-Fi only after the phone lets go; their join reports are then not
    /// heard). Absent: held for the whole `timeoutSeconds`.
    let linkHoldSeconds: Double?

    /// Seconds the link is held after the send.
    var holdAfterSend: Double { linkHoldSeconds ?? timeoutSeconds }

    /// Tries per Send or Scan (at least one).
    var connectTries: Int { max(1, connectAttempts ?? 1) }

    func validate() throws {
        if let linkHoldSeconds, !(linkHoldSeconds >= 0 && linkHoldSeconds.isFinite) {
            throw AppConfig.Failure.invalid(CodingKeys.linkHoldSeconds.rawValue)
        }
        if let connectAttempts, connectAttempts < 1 { throw AppConfig.Failure.invalid(CodingKeys.connectAttempts.rawValue) }
        guard signalStrongDbm > signalOkDbm else { throw AppConfig.Failure.invalid(CodingKeys.signalStrongDbm.rawValue) }
        guard pollIntervalSeconds > 0, pollIntervalSeconds.isFinite else {
            throw AppConfig.Failure.invalid(CodingKeys.pollIntervalSeconds.rawValue)
        }
        guard timeoutSeconds > 0, timeoutSeconds.isFinite else {
            throw AppConfig.Failure.invalid(CodingKeys.timeoutSeconds.rawValue)
        }
        guard scanCount > 0 else { throw AppConfig.Failure.invalid(CodingKeys.scanCount.rawValue) }
        guard scanTimeoutSeconds > 0, scanTimeoutSeconds.isFinite else {
            throw AppConfig.Failure.invalid(CodingKeys.scanTimeoutSeconds.rawValue)
        }
    }

    /// Cloud checks that fit the timeout (at least one).
    var pollAttempts: Int { max(1, Int((timeoutSeconds / pollIntervalSeconds).rounded(.up))) }

    private enum CodingKeys: String, CodingKey {
        case pollIntervalSeconds, timeoutSeconds, scanCount, scanTimeoutSeconds, signalStrongDbm, signalOkDbm, connectAttempts,
             linkHoldSeconds
    }

    /// How a scan reading reads to a person; nil when the device gave none.
    enum Signal { case strong, ok, weak }
    func signal(_ rssi: Int?) -> Signal? {
        guard let rssi else { return nil }
        if rssi >= signalStrongDbm { return .strong }
        return rssi >= signalOkDbm ? .ok : .weak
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

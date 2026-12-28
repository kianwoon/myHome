import BriturnBLE
import BriturnCloud
import BriturnLAN
import Foundation
import HomeReach
import TuyaBLE

/// App-level knobs read from the same bundled plist as the cloud config.
struct AppSettings: Decodable, Equatable, Sendable {
    /// How many times to re-read status after a publish before giving up.
    let statusConfirmAttempts: Int
    /// Pause before each of those reads (the cloud status lags a publish).
    let statusConfirmDelaySeconds: Double
    /// Times a write is published again when those reads still show the old
    /// value (a lost write). Optional: absent, it is never resent.
    let unconfirmedWriteRetries: Int?

    /// While the app is in front, how often light/device state is re-read
    /// (the desktop polls on the same cycle).
    let statusPollSeconds: Double
    /// After the first light-state read of a launch fails, wait this long for one quick retry
    /// instead of a full poll.
    let launchReadRetrySeconds: Double
    /// Every this-many polls the device lists are reloaded too.
    let deviceSyncEveryPolls: Int

    /// An enum datapoint with at most this many options renders as a
    /// segmented picker on the device page; more options use a menu.
    let segmentedPickerMaxOptions: Int

    /// Trailing MAC hex chars shown beside a Briturn light's name so lights
    /// that share a name can be told apart.
    let briturnIdSuffixLength: Int

    /// Timer category new schedules are filed under (existing ones keep theirs).
    let scheduleCategory: String

    /// Layout numbers and icon tables for the Home and Rooms screens.
    let home: HomeLayout

    /// Speech, history and model-settings knobs for the Voice tab and Siri.
    let voice: VoiceConfig

    /// Bluetooth-first control of Tuya devices. Optional so an older plist keeps decoding;
    /// when absent Bluetooth is not used and every command goes over the cloud as before.
    let tuyaBLE: TuyaBLERouterConfig?

    /// Adding an unbound Tuya device over Bluetooth. Optional: absent, the nearby screen has no "Add".
    let tuyaBLEActivation: TuyaBLEActivationSettings?

    /// Pacing of the "Nearby Bluetooth devices" screen. Optional: absent, it publishes every advert.
    let nearbyBluetooth: NearbyBluetoothSettings?

    /// Pacing of "Connect to Wi-Fi" over Bluetooth. Optional: absent, the device page has no such row.
    let wifiConnect: WifiConnectSettings?

    /// Adding a new Briturn light over Bluetooth. Optional: absent, the nearby screen has no "Add" for Briturn lights.
    let briturnAdd: BriturnAddConfig?

    /// Grouping Briturn lights in the cloud. Optional: absent, the light menu has no "Group lights...".
    let briturnGroups: BriturnGroupsConfig?

    /// Reading the lights' own schedules over the home network. Optional: absent, the Scheduler lists
    /// them as not read.
    let briturnLAN: BriturnLANConfig?

    /// Scene "Wait" steps. Optional: absent, the scene editor has no "Add wait" and a saved wait step cannot run.
    let scenes: SceneSettings?

    /// When a device counts as reachable and how long a tap may take (docs/reachability-design.md).
    /// Required: no value is assumed, and a missing or non-positive key fails the launch naming it.
    let reach: ReachSettings

    /// A missing, mistyped or out-of-range key throws a config error naming
    /// the key only.
    static func decode(plist data: Data) throws -> AppSettings {
        let settings: AppSettings
        do {
            settings = try PropertyListDecoder().decode(AppSettings.self, from: data)
        } catch let error as DecodingError {
            throw AppConfig.Failure.invalid(Self.fieldName(of: error))
        }
        guard settings.statusConfirmAttempts > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.statusConfirmAttempts.rawValue)
        }
        guard settings.statusConfirmDelaySeconds >= 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.statusConfirmDelaySeconds.rawValue)
        }
        guard (settings.unconfirmedWriteRetries ?? 0) >= 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.unconfirmedWriteRetries.rawValue)
        }
        guard settings.statusPollSeconds > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.statusPollSeconds.rawValue)
        }
        guard settings.launchReadRetrySeconds > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.launchReadRetrySeconds.rawValue)
        }
        guard settings.deviceSyncEveryPolls > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.deviceSyncEveryPolls.rawValue)
        }
        guard settings.segmentedPickerMaxOptions >= 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.segmentedPickerMaxOptions.rawValue)
        }
        guard settings.briturnIdSuffixLength > 0 else {
            throw AppConfig.Failure.invalid(CodingKeys.briturnIdSuffixLength.rawValue)
        }
        guard !settings.scheduleCategory.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AppConfig.Failure.invalid(CodingKeys.scheduleCategory.rawValue)
        }
        try settings.home.validate()
        try settings.voice.validate()
        do { try settings.tuyaBLE?.validate() } catch {
            throw AppConfig.Failure.invalid(CodingKeys.tuyaBLE.rawValue)
        }
        do { try settings.tuyaBLEActivation?.validate() } catch {
            throw AppConfig.Failure.invalid(CodingKeys.tuyaBLEActivation.rawValue)
        }
        try settings.nearbyBluetooth?.validate()
        try settings.wifiConnect?.validate()
        do { try settings.scenes?.validate() } catch let failure as AppConfig.Failure {
            if case .invalid(let key) = failure { throw AppConfig.Failure.invalid(CodingKeys.scenes.rawValue + "." + key) }
            throw failure
        }
        do { try settings.briturnAdd?.validate() } catch BriturnAddConfigError.invalid(let key) {
            throw AppConfig.Failure.invalid(CodingKeys.briturnAdd.rawValue + "." + key)
        }
        do { try settings.briturnGroups?.validate() } catch BriturnCloudError.notConfigured(let key) {
            throw AppConfig.Failure.invalid(CodingKeys.briturnGroups.rawValue + "." + key)
        }
        return settings
    }

    private enum CodingKeys: String, CodingKey {
        case statusConfirmAttempts, statusConfirmDelaySeconds, unconfirmedWriteRetries, statusPollSeconds, launchReadRetrySeconds, deviceSyncEveryPolls
        case segmentedPickerMaxOptions
        case briturnIdSuffixLength, scheduleCategory, home, voice, tuyaBLE, tuyaBLEActivation, nearbyBluetooth, wifiConnect, briturnAdd, briturnGroups, briturnLAN, scenes, reach
    }

    private static func fieldName(of error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return key.stringValue
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.last?.stringValue ?? "document"
        @unknown default: return "document"
        }
    }
}

import BriturnLAN
import Foundation
import TuyaCloud
import TuyaOpenAPI

/// Every value the native bridge needs beyond the protocol modules' own
/// configs. Nothing here has a built-in default: the host decodes it from its
/// own configuration, so a missing field is a decode failure, not a silent
/// literal. The Python bridge's values (bridge.py, appapi.py) are carried by
/// the host's config file and the tests' fixture, not by source.
public struct NativeBridgeConfig: Sendable, Codable, Equatable {
    public var backend: NativeBackendConfig
    public var briturn: BriturnLANConfig
    /// App API settings. `clientId`, `secret` and `region` are the fallback
    /// values; tinytuya.json's appApiClientId / appApiSecret / apiRegion win.
    public var cloud: TuyaCloudConfig
    /// Tuya IoT Core (apiKey / apiSecret) settings: region hosts, request
    /// tunables, error texts and roster fields (tinytuya's Cloud tables).
    public var openAPI: TuyaOpenAPIConfig
    public var bridge: BridgeSettings
    public var texts: BridgeTexts

    public init(backend: NativeBackendConfig, briturn: BriturnLANConfig, cloud: TuyaCloudConfig,
                openAPI: TuyaOpenAPIConfig, bridge: BridgeSettings, texts: BridgeTexts) {
        self.backend = backend
        self.briturn = briturn
        self.cloud = cloud
        self.openAPI = openAPI
        self.bridge = bridge
        self.texts = texts
    }

    /// Decodes a property list (XML or binary); a missing key throws.
    public static func decode(plist data: Data) throws -> NativeBridgeConfig {
        try PropertyListDecoder().decode(NativeBridgeConfig.self, from: data)
    }

    public static func decode(json data: Data) throws -> NativeBridgeConfig {
        try JSONDecoder().decode(NativeBridgeConfig.self, from: data)
    }
}

/// An inclusive range with the value used when a request gives none or garbage.
public struct BridgeRange: Sendable, Codable, Equatable {
    public var minimum: Double
    public var maximum: Double
    public var fallback: Double

    public init(minimum: Double, maximum: Double, fallback: Double) {
        self.minimum = minimum
        self.maximum = maximum
        self.fallback = fallback
    }

    /// `min(max(value, minimum), maximum)`, or `fallback` when the value is not a number.
    public func clamp(_ value: Double?) -> Double {
        guard let value = value, value.isFinite else { return fallback }
        return min(max(value, minimum), maximum)
    }
}

/// How a secret is masked for display (bridge.py mask_secret).
public struct SecretMask: Sendable, Codable, Equatable {
    /// Secrets up to this length show only the ellipsis.
    public var shortLimit: Int
    public var headLength: Int
    public var tailLength: Int
    public var ellipsis: String

    public init(shortLimit: Int, headLength: Int, tailLength: Int, ellipsis: String) {
        self.shortLimit = shortLimit
        self.headLength = headLength
        self.tailLength = tailLength
        self.ellipsis = ellipsis
    }
}

/// bridge.py's module constants and request limits.
public struct BridgeSettings: Sendable, Codable, Equatable {
    public var credentialsFileName: String
    public var sessionFileName: String
    /// Rescan listening window in seconds (request `window`).
    public var rescanWindow: BridgeRange
    /// Briturn scan window in seconds (request `timeout`).
    public var briturnScanTimeout: BridgeRange
    public var nameMaxLength: Int
    public var roomMaxLength: Int
    public var groupMaxLength: Int
    /// Consecutive cloudsyncs a device may be missing before it is pruned.
    public var pruneAfterMissedSyncs: Int
    /// Fields the cloud is authoritative for (CLOUD_IDENTITY_FIELDS).
    public var cloudIdentityFields: [String]
    /// Roster categories discovered locally, never pruned by the cloud.
    public var sourceOwnedCategories: [String]
    public var briturnCategory: String
    /// Name given to a newly discovered bulb: prefix + the last MAC characters.
    public var briturnNamePrefix: String
    public var briturnNameSuffixLength: Int
    /// Timer category the app files its own schedules under.
    public var scheduleCategory: String
    public var scheduleDefaultLoops: String
    /// dp history: how far back, and how many events, `dplast` reads.
    public var dpLogLookbackSeconds: Int
    public var dpLogLimit: Int
    /// The dp `dplast` reads when the request names none.
    public var defaultDPId: String
    /// Code of a schedule instruction when the spec declares no control dp.
    public var fallbackPowerCode: String
    /// Enum values a schedule writes for on / off on an enum control dp.
    public var enumOnValue: String
    public var enumOffValue: String
    /// Enum values a schedule listing shows with a leading capital, whatever their case.
    public var scheduleEnumLabels: [String]
    public var secretMask: SecretMask
    public var pollNotes: String
    /// App API region when neither tinytuya.json nor the request names one.
    public var defaultRegion: String

    public init(credentialsFileName: String, sessionFileName: String, rescanWindow: BridgeRange,
                briturnScanTimeout: BridgeRange, nameMaxLength: Int, roomMaxLength: Int, groupMaxLength: Int,
                pruneAfterMissedSyncs: Int, cloudIdentityFields: [String], sourceOwnedCategories: [String],
                briturnCategory: String, briturnNamePrefix: String, briturnNameSuffixLength: Int,
                scheduleCategory: String, scheduleDefaultLoops: String, dpLogLookbackSeconds: Int,
                dpLogLimit: Int, defaultDPId: String, fallbackPowerCode: String, enumOnValue: String,
                enumOffValue: String, scheduleEnumLabels: [String], secretMask: SecretMask, pollNotes: String,
                defaultRegion: String) {
        self.credentialsFileName = credentialsFileName
        self.sessionFileName = sessionFileName
        self.rescanWindow = rescanWindow
        self.briturnScanTimeout = briturnScanTimeout
        self.nameMaxLength = nameMaxLength
        self.roomMaxLength = roomMaxLength
        self.groupMaxLength = groupMaxLength
        self.pruneAfterMissedSyncs = pruneAfterMissedSyncs
        self.cloudIdentityFields = cloudIdentityFields
        self.sourceOwnedCategories = sourceOwnedCategories
        self.briturnCategory = briturnCategory
        self.briturnNamePrefix = briturnNamePrefix
        self.briturnNameSuffixLength = briturnNameSuffixLength
        self.scheduleCategory = scheduleCategory
        self.scheduleDefaultLoops = scheduleDefaultLoops
        self.dpLogLookbackSeconds = dpLogLookbackSeconds
        self.dpLogLimit = dpLogLimit
        self.defaultDPId = defaultDPId
        self.fallbackPowerCode = fallbackPowerCode
        self.enumOnValue = enumOnValue
        self.enumOffValue = enumOffValue
        self.scheduleEnumLabels = scheduleEnumLabels
        self.secretMask = secretMask
        self.pollNotes = pollNotes
        self.defaultRegion = defaultRegion
    }
}

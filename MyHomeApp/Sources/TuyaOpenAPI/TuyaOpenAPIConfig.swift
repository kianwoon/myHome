import Foundation

/// Everything the client needs that is not protocol structure. The host app
/// supplies it (decoded from JSON or built in code); nothing here has a
/// built-in default, so a missing value is a thrown config error.
public struct TuyaOpenAPIConfig: Sendable, Codable, Equatable {
    /// Lower-cased region code (and alias) to API host, e.g. "us" and "az" to the
    /// US host. tinytuya's `setregion` table, supplied by the host.
    public var regionHosts: [String: String]
    /// Host used for a region that is not in `regionHosts` (tinytuya: China).
    public var defaultHost: String
    public var requestTimeoutSeconds: Double
    /// `size` of one page of the all-devices roster call (tinytuya: 50).
    public var allDevicesPageSize: Int
    /// `page_size` of one page of the per-user roster call (tinytuya: 75).
    public var userDevicesPageSize: Int
    /// Devices per factory-infos call (tinytuya: 50).
    public var factoryInfoBatchSize: Int
    /// Upper bound on roster pages per listing; tinytuya has none, this only
    /// stops a server that keeps answering `has_more` from looping forever.
    public var maxPages: Int
    /// tinytuya's `error_codes` table keyed by the number as a string ("913"),
    /// the text an error dict's "Error" carries. A missing number yields "".
    public var errorMessages: [String: String]
    /// Roster fields copied from a cloud device onto its entry, in order
    /// (tinytuya `DEVICEFILE_SAVE_VALUES`; "icon" gets the images host prefixed).
    public var rosterFields: [String]
    /// Fields taken from a factory-infos reply (tinytuya: mac, uuid, sn).
    public var factoryInfoFields: [String]

    public init(regionHosts: [String: String], defaultHost: String, requestTimeoutSeconds: Double,
                allDevicesPageSize: Int, userDevicesPageSize: Int, factoryInfoBatchSize: Int, maxPages: Int,
                errorMessages: [String: String], rosterFields: [String], factoryInfoFields: [String]) {
        self.errorMessages = errorMessages
        self.rosterFields = rosterFields
        self.factoryInfoFields = factoryInfoFields
        self.regionHosts = regionHosts
        self.defaultHost = defaultHost
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.allDevicesPageSize = allDevicesPageSize
        self.userDevicesPageSize = userDevicesPageSize
        self.factoryInfoBatchSize = factoryInfoBatchSize
        self.maxPages = maxPages
    }

    /// Host for a region code, lower-cased like tinytuya's `setregion`.
    public func host(forRegion region: String) -> String {
        regionHosts[region.lowercased()] ?? defaultHost
    }

    public func errorMessage(_ number: Int) -> String { errorMessages[String(number)] ?? "" }

    /// Throws `TuyaOpenAPIError.config` naming the first unusable field.
    public func validate() throws {
        if defaultHost.isEmpty { throw TuyaOpenAPIError.config("defaultHost") }
        if !(requestTimeoutSeconds > 0) { throw TuyaOpenAPIError.config("requestTimeoutSeconds") }
        if allDevicesPageSize < 1 { throw TuyaOpenAPIError.config("allDevicesPageSize") }
        if userDevicesPageSize < 1 { throw TuyaOpenAPIError.config("userDevicesPageSize") }
        if factoryInfoBatchSize < 1 { throw TuyaOpenAPIError.config("factoryInfoBatchSize") }
        if maxPages < 1 { throw TuyaOpenAPIError.config("maxPages") }
        if rosterFields.isEmpty { throw TuyaOpenAPIError.config("rosterFields") }
        if factoryInfoFields.isEmpty { throw TuyaOpenAPIError.config("factoryInfoFields") }
        let numbers = [TuyaOpenAPIErrorNumber.cloudKey, TuyaOpenAPIErrorNumber.cloudResponse,
                       TuyaOpenAPIErrorNumber.cloudToken, TuyaOpenAPIErrorNumber.params, TuyaOpenAPIErrorNumber.cloud]
        if numbers.contains(where: { errorMessage($0).isEmpty }) { throw TuyaOpenAPIError.config("errorMessages") }
    }
}

/// The IoT Core project credentials (tinytuya `Cloud(apiRegion, apiKey,
/// apiSecret, apiDeviceID)`). Never printed: every description is redacted.
public struct TuyaOpenAPICredentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var apiRegion: String
    public var apiKey: String
    public var apiSecret: String
    /// One device id, or a comma-separated list, used to find the account's
    /// users; nil/empty selects the all-devices roster call.
    public var apiDeviceID: String?

    public init(apiRegion: String, apiKey: String, apiSecret: String, apiDeviceID: String? = nil) {
        self.apiRegion = apiRegion
        self.apiKey = apiKey
        self.apiSecret = apiSecret
        self.apiDeviceID = apiDeviceID
    }

    public var description: String { "TuyaOpenAPICredentials(region: \(apiRegion), key: <redacted>, secret: <redacted>)" }
    public var debugDescription: String { description }
}

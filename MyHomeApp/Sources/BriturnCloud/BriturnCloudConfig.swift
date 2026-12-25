import Foundation

/// Everything environment-specific the Briturn client needs. Nothing here is
/// defaulted in code: the host app supplies it (Mac: Info.plist, iOS: bundled
/// plist) and a missing or invalid value is reported, not papered over.
public struct BriturnCloudConfig: Codable, Equatable, Sendable {
    /// Token in `hostTemplate` replaced by the region's raw value.
    public static let regionToken = "%s"

    /// API host with `regionToken` where the region goes.
    public let hostTemplate: String
    /// Keychain service the session is stored under.
    public let keychainService: String
    /// Optional default for a sign-in form's region picker.
    public let defaultRegion: BriturnCloudRegion?
    /// Request-signing metadata the Briturn server expects from the app.
    public let appKey: String
    public let appSecure: String
    public let appVersion: String
    public let appBuild: String
    public let osName: String
    public let osVersion: String
    public let platform: String
    public let sdkVersion: String
    public let apiVersion: String
    /// How light states are read; nil reads them in one request after another.
    public let stateRead: StateRead?

    public struct StateRead: Codable, Equatable, Sendable {
        /// Lights asked for in one request.
        public let lightsPerRequest: Int
        /// Requests under way at the same time.
        public let parallelRequests: Int

        public init(lightsPerRequest: Int, parallelRequests: Int) {
            self.lightsPerRequest = lightsPerRequest
            self.parallelRequests = parallelRequests
        }
    }

    public init(hostTemplate: String, keychainService: String, defaultRegion: BriturnCloudRegion? = nil,
                appKey: String, appSecure: String, appVersion: String, appBuild: String,
                osName: String, osVersion: String, platform: String, sdkVersion: String, apiVersion: String,
                stateRead: StateRead? = nil) {
        self.hostTemplate = hostTemplate
        self.keychainService = keychainService
        self.defaultRegion = defaultRegion
        self.appKey = appKey
        self.appSecure = appSecure
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.osName = osName
        self.osVersion = osVersion
        self.platform = platform
        self.sdkVersion = sdkVersion
        self.apiVersion = apiVersion
        self.stateRead = stateRead
    }

    public func host(for region: BriturnCloudRegion) -> String {
        hostTemplate.replacingOccurrences(of: Self.regionToken, with: region.rawValue)
    }

    public func region(forHost host: String?) -> BriturnCloudRegion? {
        BriturnCloudRegion.allCases.first { self.host(for: $0) == host }
    }

    /// Decodes a property-list dictionary. Throws `BriturnCloudError.notConfigured`
    /// (carrying only the offending key name, never a value) when unusable.
    public static func decode(dictionary: [String: Any]) throws -> BriturnCloudConfig {
        let data: Data
        do { data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0) }
        catch { throw BriturnCloudError.notConfigured("document") }
        let config: BriturnCloudConfig
        do { config = try PropertyListDecoder().decode(BriturnCloudConfig.self, from: data) }
        catch let error as DecodingError { throw BriturnCloudError.notConfigured(fieldName(of: error)) }
        catch { throw BriturnCloudError.notConfigured("document") }
        guard config.hostTemplate.contains(regionToken) else { throw BriturnCloudError.notConfigured("hostTemplate") }
        guard !config.keychainService.isEmpty else { throw BriturnCloudError.notConfigured("keychainService") }
        if let read = config.stateRead, read.lightsPerRequest < 1 || read.parallelRequests < 1 {
            throw BriturnCloudError.notConfigured("stateRead")
        }
        return config
    }

    /// Decodes the dictionary stored under `key` in a plist document.
    public static func decode(plist data: Data, key: String) throws -> BriturnCloudConfig {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let section = root[key] as? [String: Any] else { throw BriturnCloudError.notConfigured(key) }
        return try decode(dictionary: section)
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

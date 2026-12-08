// Mac glue for the BriturnCloud module: re-exports it (so existing Mac call
// sites keep compiling), supplies the config from the app's Info.plist, and
// merges cloud lights into the bridge roster (which needs `Device`).
@_exported import BriturnCloud
import Foundation

extension BriturnCloudConfig {
    /// Info.plist key holding the config dictionary (Xcode/Info.plist).
    public static let infoDictionaryKey = "BriturnCloud"
    /// Dev override for runs without an app bundle (`swift run`, probes): path
    /// to a plist file whose root is the same dictionary.
    public static let environmentFileKey = "MYHOME_BRITURN_CONFIG"

    /// Info.plist first, then the environment file; nil (client stays inert)
    /// when neither yields a valid config.
    public static func loadForMac(bundle: Bundle = .main,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> BriturnCloudConfig? {
        if let section = bundle.object(forInfoDictionaryKey: infoDictionaryKey) as? [String: Any],
           let config = try? decode(dictionary: section) {
            return config
        }
        if let path = environment[environmentFileKey], !path.isEmpty,
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            return try? decode(dictionary: root)
        }
        return nil
    }
}

extension BriturnCloudClient {
    /// The Mac app's single client, built from `BriturnCloudConfig.loadForMac()`.
    public static let shared = BriturnCloudClient(config: BriturnCloudConfig.loadForMac())
}

extension BriturnCloudDevice {
    /// Exact MAC matches enrich local identities; cloud-only devices never inherit a stale cloud IP.
    public static func merge(local: [Device], cloud: [BriturnCloudDevice]) -> [Device] {
        let byID = Dictionary(cloud.map { ($0.canonicalID, $0) }, uniquingKeysWith: { first, _ in first })
        var merged = local.map { device -> Device in
            guard device.category.lowercased() == "briturn", let item = byID[device.id] else { return device }
            return Device(id: device.id, name: item.name, ip: device.ip, version: device.version,
                          category: device.category, group: item.groupName ?? device.group, online: device.online,
                          spec: device.spec, codes: device.codes, room: device.room)
        }
        let localIDs = Set(local.map(\.id))
        for item in cloud where !localIDs.contains(item.canonicalID) {
            merged.append(Device(id: item.canonicalID, name: item.name, ip: "", version: "Cloud",
                                 category: "briturn", group: item.groupName, online: item.online))
        }
        return merged
    }
}

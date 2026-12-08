import Foundation

/// JSON keys of the Tuya reply envelope and the objects the client reads or builds.
enum TuyaOpenAPIKeys {
    static let success = "success"
    static let result = "result"
    static let msg = "msg"
    static let code = "code"
    static let id = "id"
    static let uid = "uid"
    static let name = "name"
    static let online = "online"
    static let accessToken = "access_token"
    static let localKey = "local_key"
    static let mac = "mac"
    static let key = "key"
    static let gatewayID = "gateway_id"
    static let list = "list"
    static let devices = "devices"
    static let hasMore = "has_more"
    static let commands = "commands"
    static let value = "value"
    static let status = "status"
    static let functions = "functions"
    static let dpID = "dp_id"
    static let type = "type"
    static let values = "values"
    static let emptyValues = "{}"
}

/// The REST routes the bridge uses, exactly as tinytuya and `bridge.py` spell them.
/// Path segments are inserted verbatim (tinytuya does not encode them either).
enum TuyaOpenAPIPaths {
    static let iotDevicesPrefix = "iot-03/devices/"
    static let imagesHostPrefix = "images."
    static let iconField = "icon"
    static let rosterAllDevices = "/v1.0/iot-01/associated-users/devices"
    static let rosterUserDevices = "/v1.3/iot-03/devices"
    static let sizeParam = "size"
    static let pageSizeParam = "page_size"
    static let sourceTypeParam = "source_type"
    static let sourceTypeUser = "tuyaUser"
    static let sourceIDParam = "source_id"
    static let lastRowKeyParam = "last_row_key"

    static let propertiesPart = "specification"
    static func commandsPart(_ id: String) -> String { "\(id)/commands" }
    static func userHomes(_ uid: String) -> String { "/v1.0/users/\(uid)/homes" }
    static func homeRooms(_ home: String) -> String { "/v1.0/homes/\(home)/rooms" }
    static func roomDevices(_ home: String, _ room: String) -> String { "/v1.0/homes/\(home)/rooms/\(room)/devices" }

    static func device(_ id: String) -> String { "devices/\(id)" }
    static func userDevices(_ uid: String) -> String { "users/\(uid)/devices" }
    static func factoryInfos(_ ids: [String]) -> String { "devices/factory-infos?device_ids=" + ids.joined(separator: ",") }
    static func deviceInfo(_ id: String, _ part: String) -> String { "\(iotDevicesPrefix)\(id)/\(part)" }
    static func specifications(_ id: String) -> String { "/v1.1/devices/\(id)/specifications" }
    static func specificationsV11(_ id: String) -> String { "devices/\(id)/specifications" }
    static func deviceRoot(_ id: String) -> String { "/v1.0/devices/\(id)" }
    static func timers(_ id: String) -> String { "/v1.0/devices/\(id)/timers" }
    static func timerCategory(_ id: String, _ category: String) -> String { "\(timers(id))/categories/\(category)" }
    static func timerGroup(_ id: String, _ group: String) -> String { "\(timers(id))/groups/\(group)" }
    static func timerCategoryGroup(_ id: String, _ category: String, _ group: String) -> String {
        "\(timerCategory(id, category))/groups/\(group)"
    }
    static func timerStatus(_ id: String, _ category: String, _ group: String) -> String {
        "\(timerCategoryGroup(id, category, group))/status"
    }
}

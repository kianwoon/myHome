import Foundation

extension DeviceStore {
    /// Puts every member of a row (one device, or all lights of a group) in
    /// one room; nil or empty clears it. True only when every member saved.
    @discardableResult
    public func setRoom(members: [Device], room: String?) async -> Bool {
        var allSaved = true
        for device in members where await !setRoom(id: device.id, room: room) {
            allSaved = false
        }
        return allSaved
    }
}

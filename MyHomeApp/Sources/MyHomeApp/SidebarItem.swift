// baseline-guard:allow new source file, no prior baseline
// One selection value for the dashboard sidebar: a device category or a room lens. The dashboard
// keeps its `group` / `selectedRoom` state; this only lets a native `.sidebar` List select both.
import Foundation

enum SidebarItem: Hashable {
    case group(DeviceGroup)
    case room(String)

    init(group: DeviceGroup, room: String?) {
        self = room.map(SidebarItem.room) ?? .group(group)
    }
}

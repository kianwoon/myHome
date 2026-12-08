import Foundation
import TuyaCloud

/// One device row: identity, online state, and its product spec if known.
struct DeviceRow: Identifiable, Equatable {
    let device: TuyaDevice
    let online: Bool?
    let spec: TuyaProductSpec?
    var id: String { device.id }
}

struct RoomGroup: Identifiable, Equatable {
    /// Nil collects devices that no room claims.
    let room: String?
    let rows: [DeviceRow]
    var id: String { room ?? "" }
}

/// Devices grouped by room, loaded from the cloud.
@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var groups: [RoomGroup] = []
    @Published private(set) var errorCode: String?
    @Published private(set) var loading = false

    let service: CloudService
    let settings: AppSettings
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void
    /// Last successfully loaded lookups, kept across failed refreshes.
    private var rooms: [String: String] = [:]
    private var online: [String: Bool] = [:]
    private var specs: [String: TuyaProductSpec] = [:]

    init(service: CloudService, settings: AppSettings, onSessionExpired: @escaping () -> Void,
         onSessionUsed: @escaping () async -> Void) {
        self.service = service
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
    }

    func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let devices = try await service.devices()
            // Room, online and spec lookups only decorate the list: a failure
            // there must not hide the devices themselves.
            // A failed lookup keeps the last known values rather than wiping them.
            var decorationError: Error?
            do { rooms = try await service.roomMap() } catch { decorationError = error }
            do { online = try await service.deviceOnline() } catch { decorationError = error }
            do {
                let fresh = try await service.productSpecs(productIds: devices.map { $0.productId })
                specs.merge(fresh) { $1 }
            } catch { decorationError = error }
            let rows = devices.map {
                DeviceRow(device: $0, online: online[$0.id], spec: specs[$0.productId])
            }
            groups = Self.group(rows, rooms: rooms)
            if let decorationError = decorationError, ErrorText.isSession(decorationError) {
                onSessionExpired()
                return
            }
            errorCode = decorationError.map(ErrorText.code)
            await onSessionUsed()
        } catch {
            if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
        }
    }

    /// Named rooms sorted by name, unassigned devices last.
    static func group(_ rows: [DeviceRow], rooms: [String: String]) -> [RoomGroup] {
        let byRoom = Dictionary(grouping: rows) { rooms[$0.device.id] }
        let named = byRoom.keys.compactMap { $0 }.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        var result = named.map { RoomGroup(room: $0, rows: sorted(byRoom[$0] ?? [])) }
        if let rest = byRoom[nil] { result.append(RoomGroup(room: nil, rows: sorted(rest))) }
        return result
    }

    private static func sorted(_ rows: [DeviceRow]) -> [DeviceRow] {
        rows.sorted { $0.device.name.localizedStandardCompare($1.device.name) == .orderedAscending }
    }
}

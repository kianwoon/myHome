import Foundation
import TuyaCloud

/// One boolean datapoint, derived purely from the product spec.
struct BooleanControl: Identifiable, Equatable {
    let dpId: String
    let code: String
    var id: String { dpId }
}

/// Controls and live values for one device. Which dps are controls comes only
/// from the product spec (every boolean-type dp); nothing is named here.
@MainActor
final class DeviceModel: ObservableObject {
    /// Spec type name the TuyaCloud library normalises booleans to.
    static let booleanType = "Boolean"

    @Published private(set) var values: [String: Bool] = [:]
    @Published private(set) var errorCode: String?
    @Published private(set) var busyDp: String?

    let row: DeviceRow
    let controls: [BooleanControl]
    private let service: CloudService
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void

    init(row: DeviceRow, service: CloudService, onSessionExpired: @escaping () -> Void,
         onSessionUsed: @escaping () async -> Void) {
        self.row = row
        self.service = service
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
        self.controls = Self.controls(from: row.spec)
    }

    static func controls(from spec: TuyaProductSpec?) -> [BooleanControl] {
        guard let spec = spec else { return [] }
        return spec.spec
            .filter { $0.value.type.caseInsensitiveCompare(booleanType) == .orderedSame }
            .map { BooleanControl(dpId: $0.key, code: $0.value.code) }
            .sorted { $0.dpId.localizedStandardCompare($1.dpId) == .orderedAscending }
    }

    func load() async {
        await readStatus()
    }

    func set(_ control: BooleanControl, to value: Bool) async {
        busyDp = control.dpId
        defer { busyDp = nil }
        do {
            try await service.publishDPS(
                deviceId: row.device.id, dps: TuyaJSONObject([(control.dpId, .bool(value))]))
            errorCode = nil
        } catch {
            handle(error)
        }
        await readStatus()
    }

    private func readStatus() async {
        do {
            let status = try await service.deviceStatus(deviceId: row.device.id)
            var next: [String: Bool] = [:]
            for control in controls {
                if let value = status[control.dpId]?.boolValue { next[control.dpId] = value }
            }
            values = next
            await onSessionUsed()
        } catch {
            handle(error)
        }
    }

    private func handle(_ error: Error) {
        if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
    }
}

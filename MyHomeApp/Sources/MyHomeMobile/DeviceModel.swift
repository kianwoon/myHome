import Foundation
import TuyaCloud

/// One boolean datapoint, derived purely from the product spec.
struct BooleanControl: Identifiable, Equatable {
    let dpId: String
    let code: String
    /// False only when the product spec marks the dp read-only.
    let writable: Bool
    var id: String { dpId }
}

/// Controls and live values for one device. Which dps are controls comes only
/// from the product spec (every boolean-type dp); nothing is named here.
@MainActor
final class DeviceModel: ObservableObject {
    /// Spec type name the TuyaCloud library normalises booleans to.
    static let booleanType = "Boolean"
    /// Shown when the cloud never reported the value that was sent.
    static let notConfirmedCode = "STATE_NOT_CONFIRMED"

    @Published private(set) var values: [String: Bool] = [:]
    @Published private(set) var errorCode: String?
    @Published private(set) var busyDp: String?

    let row: DeviceRow
    let controls: [BooleanControl]
    /// The control that means "power" under the configured rule; nil when there is none.
    let powerControl: BooleanControl?
    private let service: CloudService
    private let settings: AppSettings
    private let onSessionExpired: () -> Void
    private let onSessionUsed: () async -> Void

    init(row: DeviceRow, service: CloudService, settings: AppSettings,
         onSessionExpired: @escaping () -> Void, onSessionUsed: @escaping () async -> Void) {
        self.row = row
        self.service = service
        self.settings = settings
        self.onSessionExpired = onSessionExpired
        self.onSessionUsed = onSessionUsed
        self.controls = Self.controls(from: row.spec)
        self.powerControl = settings.home.primaryPowerRule.pick(from: controls)
    }

    static func controls(from spec: TuyaProductSpec?) -> [BooleanControl] {
        guard let spec = spec else { return [] }
        return spec.spec
            .filter { $0.value.type.caseInsensitiveCompare(booleanType) == .orderedSame }
            .map { BooleanControl(dpId: $0.key, code: $0.value.code, writable: $0.value.isWritable) }
            .sorted { $0.dpId.localizedStandardCompare($1.dpId) == .orderedAscending }
    }

    /// Why the control list is empty (spec not loaded vs. nothing switchable).
    var emptyMessage: String {
        row.spec == nil ? "Controls unavailable: product spec not loaded. Pull to refresh." : "No on/off controls for this device."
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
        } catch {
            handle(error)
            await readStatus()
            return
        }
        errorCode = nil
        // The cloud status lags a publish by a few seconds: show what was
        // sent, then confirm against the cloud instead of snapping back.
        values[control.dpId] = value
        await confirm(control, value)
    }

    /// Re-reads status until the cloud shows `value`; gives up after the
    /// configured attempts and shows the cloud's value with an error code.
    private func confirm(_ control: BooleanControl, _ value: Bool) async {
        var latest: [String: Bool]?
        for _ in 0..<settings.statusConfirmAttempts {
            do { try await Task.sleep(for: .seconds(settings.statusConfirmDelaySeconds)) } catch { return }
            guard let read = await fetchValues() else { return }
            latest = read
            if read[control.dpId] == value {
                values = read
                return
            }
            values.merge(read.filter { $0.key != control.dpId }) { $1 }
        }
        if let latest = latest { values = latest }
        errorCode = Self.notConfirmedCode
    }

    private func readStatus() async {
        if let next = await fetchValues() { values = next }
    }

    /// Current boolean values from the cloud; nil (error recorded) on failure.
    private func fetchValues() async -> [String: Bool]? {
        do {
            let status = try await service.deviceStatus(deviceId: row.device.id)
            var next: [String: Bool] = [:]
            for control in controls {
                if let value = status[control.dpId]?.boolValue { next[control.dpId] = value }
            }
            await onSessionUsed()
            return next
        } catch {
            handle(error)
            return nil
        }
    }

    private func handle(_ error: Error) {
        if ErrorText.isSession(error) { onSessionExpired() } else { errorCode = ErrorText.code(error) }
    }
}

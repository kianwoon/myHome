import Foundation
import HomeReach
import TuyaCloud

/// What the "Brightness" bar reads and sets: the dimmable lights of the whole home or of one room,
/// Briturn lights and Tuya devices alike. Which of them it touches is `LitBrightness`'s rule.
extension HomeContext {
    private static let briturnLitPrefix = "briturn:"
    private static let tuyaLitPrefix = "tuya:"

    /// A Tuya device's dimmer: the datapoint that takes the level and the light's own state.
    private struct TuyaDimmer {
        let id: String
        let model: DeviceModel
        let dpId: String
        /// The light's own switch, or the power dp of a device that is itself a light.
        let switchDp: String
        let range: ClosedRange<Double>
        let step: Double
        let isOn: Bool?

        @MainActor var light: LitLight {
            LitLight(id: id, isOn: isOn, percent: model.dpValues[dpId]?.numberValue.flatMap {
                LitBrightness.percent(raw: $0, in: range)
            })
        }
    }

    /// Nil when the device is not a dimmable light. A value counts as on only while the reach model
    /// says the device's reading is current.
    private func tuyaDimmer(_ row: DeviceRow) -> TuyaDimmer? {
        guard let model = deviceModel(row) else { return nil }
        var found: (dpId: String, range: TuyaValueRange)?
        for datapoint in model.datapoints where datapoint.writable && datapoint.code.hasPrefix(LitTuyaCodes.brightnessPrefix) {
            if case .number(let range) = datapoint.kind, range.max > 0, range.max > range.min {
                found = (datapoint.dpId, range)
                break
            }
        }
        guard let found else { return nil }
        let switchDp: String
        if let own = model.controls.first(where: { LitTuyaCodes.lightSwitch.contains($0.code) }) {
            switchDp = own.dpId
        } else if GlowTheme.metrics.litBrightness.lightCategories.contains(row.device.category),
                  let power = model.powerControl {
            switchDp = power.dpId
        } else {
            return nil
        }
        // A light's own switch is judged by its own value, never by the fan's power reading.
        let isOn = model.isWriting(switchDp) ? nil
            : switchDp == model.powerControl?.dpId ? model.isOn : model.currentBool(switchDp)
        return TuyaDimmer(id: Self.tuyaLitPrefix + row.id, model: model, dpId: found.dpId, switchDp: switchDp,
                          range: Double(found.range.min)...Double(found.range.max),
                          step: Double(found.range.step), isOn: isOn)
    }

    private func tuyaDimmers(_ rows: [DeviceRow]) -> [TuyaDimmer] {
        rows.compactMap { tuyaDimmer($0) }
    }

    /// The lit lights of a room, or of the whole home (nil, unassigned light groups included), as
    /// they are now; nil when none is on.
    func litBrightness(roomID: String?) -> LitBrightness? {
        let groups: [BriturnGroup]
        let devices: [DeviceRow]
        if let roomID {
            guard let room = room(id: roomID) else { return nil }
            groups = room.groups
            devices = room.devices
        } else {
            groups = briturnGroups
            devices = (tuya?.allRows ?? []).filter { !isHiddenFromHome(.device($0)) }
        }
        let briturnLights = groups.flatMap(\.controllable).filter(\.supportsBrightness).map { row in
            LitLight(id: Self.briturnLitPrefix + row.id, isOn: row.stale ? nil : row.isOn,
                     percent: row.state?.brightnessPercent, percentIsOld: row.stateViaBLE)
        }
        var seen = Set<String>()
        return LitBrightness((briturnLights + tuyaDimmers(devices).map(\.light)).filter { seen.insert($0.id).inserted })
    }

    private func briturnIDs(_ ids: [String]) -> [String] {
        ids.filter { $0.hasPrefix(Self.briturnLitPrefix) }.map { String($0.dropFirst(Self.briturnLitPrefix.count)) }
    }

    /// Whether a light that took a level over Bluetooth has not been read since.
    func awaitsBrightnessReading(_ ids: [String]) -> Bool { briturn.awaitsReading(briturnIDs(ids)) }

    /// The one state read after a brightness send.
    func readBackBrightness(_ ids: [String]) async {
        if !briturnIDs(ids).isEmpty { await briturn.pollStates() }
    }

    /// Sets the listed lights (`LitBrightness.ids`) that are still on. Returns how many did not respond;
    /// `settled` hears of each light as it finishes, with whether it responded.
    func setLitBrightness(_ percent: Int, ids: [String], settled: @escaping @MainActor (Bool) -> Void) async -> Int {
        let lightIDs = briturnIDs(ids)
        // Each Tuya light is read again just before its write: that read decides, not what is shown.
        let dimmers = tuyaDimmers(tuya?.allRows ?? []).filter { ids.contains($0.id) }
        async let lights = briturn.setLitBrightness(ids: lightIDs, percent: percent, settled: settled)
        async let devices = sendBrightness(percent, to: dimmers, settled: settled)
        let (lightFailures, deviceFailures) = await (lights, devices)
        return lightFailures + deviceFailures
    }

    private func sendBrightness(_ percent: Int, to dimmers: [TuyaDimmer],
                                settled: @escaping @MainActor (Bool) -> Void) async -> Int {
        await withTaskGroup(of: Bool.self) { group in
            for dimmer in dimmers {
                let raw = Int(LitBrightness.raw(percent: percent, in: dimmer.range, step: dimmer.step))
                group.addTask { @MainActor in
                    let ok: Bool
                    switch await dimmer.model.set(dpId: dimmer.dpId, value: .int(raw), onlyWhileOn: dimmer.switchDp) {
                    // Nil: the light reads off, or a newer write to it took over.
                    case .done, nil: ok = true
                    case .sentNotConfirmed, .didNotRespond: ok = false
                    }
                    settled(ok)
                    return ok
                }
            }
            return await group.reduce(0) { $1 ? $0 : $0 + 1 }
        }
    }
}

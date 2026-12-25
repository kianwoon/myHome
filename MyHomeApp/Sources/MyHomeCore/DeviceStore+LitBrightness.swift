// The "Brightness" bar: one level for every light that is ON, and nothing for any other. Which
// lights those are is read from the store at the moment of the write; the rule itself is
// `LitBrightness` (HomeReach). No path here sends a power command, and none sends to a light that
// reads off or unknown.

import BriturnBLE
import BriturnCloud
import Foundation
import HomeReach

extension DeviceStore {
    /// The dimmable, reachable lights among `devices`, each with its own switch state.
    public func litLights(in devices: [Device]) -> [LitLight] {
        devices.compactMap { isBriturn($0) ? litBriturnLight($0) : litTuyaLight($0) }
    }

    /// Nil when none of `devices` has a light that is on.
    public func litBrightness(in devices: [Device]) -> LitBrightness? {
        LitBrightness(litLights(in: devices))
    }

    /// Sets the lights of `devices` that are on now to `percent`. Returns how many did not respond;
    /// a light found to be off on the way is left alone and is not counted. `settled` hears of each
    /// light once, as it finishes, with whether it responded.
    @discardableResult
    public func setLitBrightness(_ percent: Int, in devices: [Device],
                                 settled: (@MainActor (Bool) -> Void)? = nil) async -> Int {
        guard let lit = litBrightness(in: devices) else { return 0 }
        let level = LitBrightness.clamped(percent)
        let ids = Set(lit.ids)
        let targets = devices.filter { ids.contains($0.id) }
        let briturn = targets.filter { isBriturn($0) }
        let cloud = briturn.filter { briturnCloudDevices[$0.id] != nil && !litRoutesOverBLE($0) }
        let single = targets.filter { device in !cloud.contains { $0.id == device.id } }

        return await withTaskGroup(of: Int.self) { group in
            if !cloud.isEmpty {
                group.addTask { @MainActor in
                    await self.setLitCloud(cloud, level, LitWaiting(cloud.map(\.id), settled: settled))
                }
            }
            for device in single {
                group.addTask { @MainActor in
                    let ok: Bool
                    if !self.isBriturn(device) {
                        ok = await self.setLitTuya(device, level)
                    } else if self.litRoutesOverBLE(device) {
                        ok = await self.setLitBLE(device, level)
                    } else {
                        ok = await self.setLitLAN(device, level)
                    }
                    settled?(ok)
                    return ok ? 0 : 1
                }
            }
            return await group.reduce(0, +)
        }
    }

    /// A light group's brightness slider: while a member is on only the lit members are written; a
    /// group that is wholly off keeps the group write. True when the gesture went through.
    public func setGroupBrightness(_ group: String, _ percent: Int) async -> Bool {
        let memberDevices = members(of: group)
        guard memberDevices.contains(where: { power(for: $0) == true }) else {
            let acks = await setBriturnGroupState(group, brightness: percent)
            return acks.values.contains { if case .failed = $0 { return false } else { return true } }
        }
        guard let lit = litBrightness(in: memberDevices) else { return false }
        return await setLitBrightness(percent, in: memberDevices) < lit.ids.count
    }

    // MARK: - Which lights

    private func litBriturnLight(_ device: Device) -> LitLight? {
        if let cloudDevice = briturnCloudDevices[device.id] {
            guard cloudDevice.supportsLighting,
                  cloudDevice.functions.contains(BriturnControlRange.colourFunction)
                      || cloudDevice.functions.contains(BriturnControlRange.whiteFunction) else { return nil }
        }
        guard reachability(for: device) != .offline else { return nil }
        return LitLight(id: device.id, isOn: power(for: device),
                        percent: briturnDisplayBrightness(device.id).map { Int($0.rounded()) })
    }

    /// The first writable brightness value of a Tuya device, with a declared range.
    private func litBrightnessCapability(_ device: Device) -> Capability? {
        capabilities(for: device).first {
            $0.kind == .integer && $0.isInteractive && $0.code.hasPrefix(LitTuyaCodes.brightnessPrefix)
        }
    }

    /// The data point of the light's own switch, when it has one.
    private func litOwnSwitch(_ device: Device) -> String? {
        let booleans = capabilities(for: device).filter { $0.kind == .boolean }
        return LitTuyaCodes.lightSwitch.lazy.compactMap { code in booleans.first { $0.code == code } }.first?.dpId
    }

    /// Its own reading, not the device's power: the light may be on while the fan is off, and a
    /// light whose switch is not the usual power data point is judged the same way. An "off" just
    /// made here is in the current values before any device has reported it, and wins.
    private func litSwitchIsOn(_ device: Device, dpId: String) -> Bool? {
        guard case .live(let on, _) = tuyaSwitch(device, dpId: dpId) else { return nil }
        return on && dps(for: device)[dpId]?.boolValue != false
    }

    /// The switch of the light in a device that is something else first (a ceiling fan), on or off;
    /// nil when it has none.
    private func litOwnLight(_ device: Device) -> String? {
        guard isPlainTuya(device), device.kind != .light, tuyaHasPower(device),
              let dpId = litOwnSwitch(device), dpId != tuyaPowerDp(device) else { return nil }
        return dpId
    }

    /// Whether a fan's own light is on, whatever the fan does.
    public func ownLightIsOn(_ device: Device) -> Bool {
        litOwnLight(device).map { litSwitchIsOn(device, dpId: $0) == true } ?? false
    }

    /// Whether a fan has a light of its own with no current reading.
    func ownLightIsUnknown(_ device: Device) -> Bool {
        litOwnLight(device).map { litSwitchIsOn(device, dpId: $0) == nil } ?? false
    }

    /// Switches a device off with its own light; true when everything took it. A light with no current
    /// reading is told too, as the device itself is: it may well be on.
    public func turnAllOff(_ device: Device) async -> Bool {
        var ok = true
        if let dpId = litOwnLight(device), litSwitchIsOn(device, dpId: dpId) != false {
            ok = await setDps(device, [dpId: false], optimistic: [dpId: .bool(false)])
            if case .live(false, _) = tuyaPower(device) { return ok }
        }
        // A device whose spec has no power switch at all gets no write to one.
        if isPlainTuya(device), let spec = device.spec, spec[tuyaPowerDp(device)] == nil { return ok }
        return await toggle(device, to: false) && ok
    }

    private func litTuyaLight(_ device: Device) -> LitLight? {
        guard isPlainTuya(device), isTuyaReachable(device),
              let level = litBrightnessCapability(device),
              let low = level.minValue, let high = level.maxValue, low <= high else { return nil }
        let isOn: Bool?
        if let dpId = litOwnSwitch(device) {
            isOn = litSwitchIsOn(device, dpId: dpId)
        } else if device.kind == .light {
            isOn = power(for: device)
        } else {
            return nil
        }
        let percent = dps(for: device)[level.dpId]?.doubleValue.flatMap { LitBrightness.percent(raw: $0, in: low...high) }
        return LitLight(id: device.id, isOn: isOn, percent: percent)
    }

    // MARK: - Sends

    /// Whether Bluetooth is how this light is written: same rule as the group write for cloud-listed
    /// lights (cloud offline, or listed for Bluetooth only), and as `setBriturn` for the rest.
    private func litRoutesOverBLE(_ device: Device) -> Bool {
        if let cloudDevice = briturnCloudDevices[device.id] {
            return (cloudDevice.isBluetoothOnly || isCloudOffline(device))
                && isBLEAvailable(for: device) && bleKey(for: device) != nil
        }
        return device.isBLE || !device.hasAddress || routesWriteOverBLEFirst(device)
    }

    /// The lights of one cloud send that have not finished, so that each is reported once.
    @MainActor private final class LitWaiting {
        private var ids: Set<String>
        private let settled: (@MainActor (Bool) -> Void)?

        init(_ ids: [String], settled: (@MainActor (Bool) -> Void)?) {
            self.ids = Set(ids)
            self.settled = settled
        }

        func finish(_ finished: some Sequence<String>, responded: Bool) {
            for id in finished where ids.remove(id) != nil { settled?(responded) }
        }
    }

    private func setLitCloud(_ devices: [Device], _ level: Int, _ waiting: LitWaiting) async -> Int {
        // The failed cloud call stamps a write of its own; an advert is judged against the one before it.
        let wroteBefore = lastUserWriteAt
        let confirmed = await controlBriturnCloud(devices, on: nil, color: nil, brightness: level, cct: nil, onlyIfOn: true) {
            await waiting.finish($0, responded: true)
        }
        if confirmed {
            waiting.finish(devices.map(\.id), responded: true)
            return 0
        }
        let unconfirmed = devices.filter { statusErrors[$0.id] != nil }
        let retried = Set(unconfirmed.map(\.id))
        waiting.finish(devices.map(\.id).filter { !retried.contains($0) }, responded: true)
        let results = await withTaskGroup(of: Bool.self) { group in
            for device in unconfirmed {
                let since = wroteBefore[device.id] ?? .distantPast
                group.addTask { @MainActor in
                    var ok = false
                    if self.isBLEAvailable(for: device), self.bleKey(for: device) != nil {
                        ok = await self.setLitBLE(device, level, wroteAt: since)
                    }
                    waiting.finish([device.id], responded: ok)
                    return ok
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        let failed = results.filter { !$0 }.count
        if failed == 0, !results.isEmpty { briturnCloudError = nil }
        return failed
    }

    /// Bluetooth has no pre-read, so only the light's own advert can vouch for it: it must say on,
    /// still be current, and be newer than the last write (`wroteAt`, else the latest one). An advert
    /// that says off, or a light switched off here since, is left alone (true); no current advert is a
    /// light that did not respond (false).
    private func setLitBLE(_ device: Device, _ level: Int, wroteAt: Date? = nil) async -> Bool {
        let lastWrite = max(wroteAt ?? lastUserWriteAt[device.id] ?? .distantPast,
                            lastPowerWriteAt[device.id] ?? .distantPast)
        guard let key = bleKey(for: device), isBLEKeyLive(key),
              await heardAdvert(key, after: lastWrite),
              let advert = bleStateReadHook?(key) ?? BLEManager.shared.state(for: key) else {
            statusErrors[device.id] = bleUnreachableReason(for: device)
            return false
        }
        guard advert.on, power(for: device) != false else { return true }
        if case .failed = await setBriturnViaBLE(device, on: nil, color: nil, brightness: level, white: false) { return false }
        return true
    }

    /// Whether a current advert newer than `write` is heard. A light heard lately but not since that
    /// write is given the tap budget to advertise again; an older advert never counts.
    private func heardAdvert(_ key: String, after write: Date) async -> Bool {
        func current() -> Date? {
            bleLastAdvert(key).flatMap { Date().timeIntervalSince($0) <= Self.bleStateMaxAge ? $0 : nil }
        }
        guard var heard = current() else { return false }
        if heard > write { return true }
        guard let config = tuyaReach.config else { return false }
        let giveUp = Date().addingTimeInterval(config.settings.tapBudgetSeconds)
        let step = UInt64(config.confirmReadDelaySeconds * Self.nanosecondsPerSecond)
        while heard <= write {
            guard Date() < giveUp, !Task.isCancelled else { return false }
            try? await Task.sleep(nanoseconds: step)
            guard let next = current() else { return false }
            heard = next
        }
        return true
    }

    /// A light with only a LAN path: read it first, write only if it answers on. The group command is
    /// never used here, because it addresses every member.
    private func setLitLAN(_ device: Device, _ level: Int) async -> Bool {
        let read: BriturnState?
        if let hook = briturnLANReadHook {
            read = await hook(device)
        } else if Self.isUnderXCTest {
            read = nil   // never a real socket from the test host
        } else {
            read = await FluxClient.query(ip: device.ip)
        }
        let canUseBLE = bleKey(for: device) != nil
        guard let read else {
            if canUseBLE { return await setLitBLE(device, level) }
            statusErrors[device.id] = Self.lanMissMessage
            return false
        }
        applyBriturnWireState(device.id, read, authoritative: true)
        guard read.on else { return true }
        lastUserWriteAt[device.id] = Date()
        let reply = try? await bridge.request(["cmd": "briturnset", "id": device.id, "brightness": level], timeout: 30)
        guard reply?["ok"] as? Bool == true else {
            if canUseBLE { return await setLitBLE(device, level) }
            statusErrors[device.id] = reply?["error"] as? String ?? Self.lanMissMessage
            return false
        }
        statusErrors[device.id] = nil
        if let raw = reply?["status"] as? [String: Any], let state = BriturnState(reply: raw) {
            applyBriturnWireState(device.id, state, authoritative: true)
            lastWriteReadback[device.id] = (state, Date())
        }
        return true
    }

    private func setLitTuya(_ device: Device, _ level: Int) async -> Bool {
        guard let capability = litBrightnessCapability(device),
              let low = capability.minValue, let high = capability.maxValue else { return false }
        // What the app remembers may be minutes old (a wall switch, another app): write only to a light
        // that answers on now.
        guard let switchDp = litOwnSwitch(device) ?? (device.kind == .light ? Self.tuyaPowerDp : nil),
              await waitForTapToEnd(device.id) else { return false }
        guard let answer = await readLitTuya(device), let on = answer[switchDp]?.boolValue else {
            statusErrors[device.id] = Self.lanMissMessage
            return false
        }
        guard on, dps(for: device)[switchDp]?.boolValue != false else { return true }
        let raw = LitBrightness.raw(percent: level, in: low...high, step: capability.step)
        return await setDps(device, [capability.dpId: Int(raw)], optimistic: [capability.dpId: .number(raw)])
    }

    /// The device's status now, recorded like any read; nil when nothing current answered. The cloud's
    /// kept values of a device it does not call online are not an answer.
    private func readLitTuya(_ device: Device) async -> [String: DPSValue]? {
        let id = device.id
        let budget = tuyaReach.config?.settings.tapBudgetSeconds ?? Self.statusRequestTimeout
        let started = Date()
        if case .success(let decoded, let viaCloud) = await fetchStatus(for: id, timeout: budget) {
            if viaCloud, cloudOnline[id] != true {
                if cloudOnline[id] == false { dropTuyaSwitchReads(id) }
            } else {
                if !readPredatesUserWrite(id, startedAt: started) { applyStatus(id, decoded: decoded, viaCloud: viaCloud) }
                return decoded
            }
        }
        // The status request needs a LAN address; a device only heard over Bluetooth is asked there.
        guard let read = await readBluetooth(id, wanted: tuyaNearby.contains(id), timeout: budget) else { return nil }
        if !readPredatesUserWrite(id, startedAt: started) {
            applyStatus(id, decoded: dps(for: device).merging(read.dps) { _, new in new },
                        via: .bluetooth, recordsRead: false)
            noteTuyaStatus(id, decoded: read.dps, via: .bluetooth, partial: true)
        }
        return read.dps
    }
}

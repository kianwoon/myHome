import BriturnCloud
import Foundation
import KEFControl
import TuyaCloud

/// What a scene step can do to a target, read only from the target's own data:
/// power when it can be switched, the writable datapoints of a Tuya device's
/// spec, the look controls a light group supports. Nothing here names a
/// device, a code or an app.
@MainActor
struct SceneOptions {
    let context: HomeContext

    enum LightKind: String, CaseIterable {
        case brightness, white, colour
    }

    /// One thing a step can set; `MobileSceneAction` carries the value.
    enum Choice: Hashable {
        case power
        case datapoint(String)
        case light(LightKind)
        /// Speakers.
        case input, volume, mute
    }

    /// Targets grouped for a picker: rooms, light groups, then devices, each sorted by name.
    struct TargetGroup {
        let title: String
        let targets: [HomeTarget]
    }

    // MARK: - Targets

    /// Everything a step could be about: targets that offer at least one choice.
    var groups: [TargetGroup] {
        let usable = HomeTargets(context: context).all.filter { !choices(for: $0).isEmpty }
        func sorted(_ list: [HomeTarget]) -> [HomeTarget] {
            list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let rooms = usable.filter { $0.kind == "room" }
        let lights = usable.filter { $0.kind == "lightGroup" }
        let rest = usable.filter { $0.kind != "room" && $0.kind != "lightGroup" }
        return [TargetGroup(title: String(localized: "scene.group.rooms"), targets: sorted(rooms)),
                TargetGroup(title: String(localized: "scene.group.lights"), targets: sorted(lights)),
                TargetGroup(title: String(localized: "scene.group.devices"), targets: sorted(rest))]
            .filter { !$0.targets.isEmpty }
    }

    func target(key: String) -> HomeTarget? { HomeTargets(context: context).target(key: key) }

    // MARK: - Choices

    func choices(for target: HomeTarget?) -> [Choice] {
        guard let target = target else { return [] }
        var list: [Choice] = []
        if canPower(target) { list.append(.power) }
        list += datapoints(for: target).map { Choice.datapoint($0.dpId) }
        if let group = lightGroup(target) {
            if group.supportsBrightness { list.append(.light(.brightness)) }
            if group.supportsWhite { list.append(.light(.white)) }
            if group.supportsColour { list.append(.light(.colour)) }
        }
        if speakerId(target) != nil { list += [.input, .volume, .mute] }
        return list
    }

    /// The speaker a step targets; nil for anything else.
    func speakerId(_ target: HomeTarget?) -> String? {
        guard case .item(.speaker(let record))? = target else { return nil }
        return record.id
    }

    /// The volumes a speaker takes: the configured range, held to the speaker's own ceiling.
    func volumeRange(_ target: HomeTarget?) -> ClosedRange<Int> {
        let range = context.speakers.config.volumeRange
        guard let id = speakerId(target) else { return range.lowerBound...range.upperBound }
        return range.lowerBound...max(context.speakers.volumeCeiling(id), range.lowerBound)
    }

    /// Whether the target has a power switch, regardless of whether it is reachable right now.
    func canPower(_ target: HomeTarget) -> Bool {
        switch target {
        case .room(let room): return room.items.contains { canPower(HomeTarget.item($0)) }
        case .item(.device(let row)): return context.deviceModel(row)?.powerControl != nil
        case .item(.lights(let group)): return group.rows.contains(where: \.canSwitch)
        case .item(.speaker): return true
        case .item(.cast): return false
        }
    }

    /// A Tuya device's writable controls the editor can set (no read-only text).
    func datapoints(for target: HomeTarget?) -> [DatapointControl] {
        guard case .item(.device(let row))? = target else { return [] }
        return (context.deviceModel(row)?.settableDatapoints ?? []).filter { $0.kind != .text }
    }

    func lightGroup(_ target: HomeTarget?) -> BriturnGroup? {
        guard case .item(.lights(let stale))? = target else { return nil }
        return context.briturnGroups.first { $0.id == stale.id } ?? stale
    }

    func choice(of action: MobileSceneAction) -> Choice? {
        switch action {
        case .power: return .power
        case .datapoint(let dpId, _): return .datapoint(dpId)
        case .light(.brightness): return .light(.brightness)
        case .light(.white): return .light(.white)
        case .light(.colour): return .light(.colour)
        case .input: return .input
        case .volume: return .volume
        case .mute: return .mute
        // A wait is not a choice on a target; the editor gives it its own row.
        case .wait, .unsupported: return nil
        }
    }

    func title(of choice: Choice, target: HomeTarget?) -> String {
        switch choice {
        case .power: return String(localized: "scene.choice.power")
        case .datapoint(let dpId): return datapoints(for: target).first { $0.dpId == dpId }?.label ?? dpId
        case .light(.brightness): return String(localized: "scene.choice.brightness")
        case .light(.white): return String(localized: "scene.choice.white")
        case .light(.colour): return String(localized: "scene.choice.colour")
        case .input: return String(localized: "speaker.input")
        case .volume: return String(localized: "speaker.volume")
        case .mute: return String(localized: "speaker.mute")
        }
    }

    /// The action a freshly picked choice starts with.
    func defaultAction(_ choice: Choice, target: HomeTarget?) -> MobileSceneAction {
        let percent = BriturnControlRange.percent
        switch choice {
        case .power: return .power(true)
        case .datapoint(let dpId):
            guard let control = datapoints(for: target).first(where: { $0.dpId == dpId }) else { return .blank }
            return .datapoint(dpId: dpId, value: ScheduleEditView.defaultValue(for: control))
        case .light(.brightness): return .light(.brightness(percent.upperBound))
        case .light(.white): return .light(.white(cct: (percent.lowerBound + percent.upperBound) / 2, brightness: percent.upperBound))
        case .light(.colour):
            let full = BriturnControlRange.channelMax
            return .light(.colour(hex: BriturnColour.hex((full, full, full)), brightness: percent.upperBound))
        // A speaker step starts from what the speaker plays and how loud it is now.
        case .input:
            let now = speakerId(target).flatMap { context.speakers.state($0)?.input }
            return (now ?? KEFInput.selectable.first).map { .input($0.wireValue) } ?? .blank
        case .volume:
            let range = volumeRange(target)
            let now = speakerId(target).flatMap { context.speakers.state($0)?.volume }
            return .volume(now ?? (range.lowerBound + range.upperBound) / 2)
        case .mute: return .mute(true)
        }
    }

    // MARK: - Wording

    /// What a step asks for, worded for the result text ("Brightness 40%").
    func summary(of action: MobileSceneAction, target: HomeTarget?) -> String {
        switch action {
        case .power(let on): return Self.onOff(on)
        case .datapoint(let dpId, let value):
            guard let control = datapoints(for: target).first(where: { $0.dpId == dpId }) else { return dpId }
            return String(localized: "scene.summary.datapoint \(control.label) \(Self.valueText(value, control))")
        case .light(.brightness(let level)): return String(localized: "scene.light.brightness \(level)")
        case .light(.white(let cct, let level)): return String(localized: "scene.light.white \(cct) \(level)")
        case .light(.colour(let hex, let level)): return String(localized: "scene.light.colour \(hex) \(level)")
        case .input(let input):
            return String(localized: "scene.summary.datapoint \(title(of: .input, target: target)) \(KEFInput(wireValue: input).label)")
        case .volume(let level):
            return String(localized: "scene.summary.datapoint \(title(of: .volume, target: target)) \(String(localized: "scene.percent \(level)"))")
        case .mute(let muted):
            return String(localized: "scene.summary.datapoint \(title(of: .mute, target: target)) \(Self.onOff(muted))")
        case .wait(let seconds): return String(localized: "scene.summary.wait \(seconds)")
        case .unsupported: return String(localized: "scene.action.unsupported")
        }
    }

    /// The plist's wait settings; nil when the section is absent.
    var sceneSettings: SceneSettings? { context.settings?.scenes }

    static func onOff(_ on: Bool) -> String {
        String(localized: on ? "device.value.on" : "device.value.off")
    }

    /// A raw value as the control shows it: on/off, a readable option, a number with its unit.
    static func valueText(_ value: TuyaJSON, _ control: DatapointControl) -> String {
        switch control.kind {
        case .boolean: return value.boolValue.map(onOff) ?? ""
        case .choice: return value.stringValue.map(TuyaDPSpec.readable) ?? ""
        case .number(let range):
            return value.numberValue.map {
                range.text(raw: Int($0.rounded()), code: control.code, offText: onOff(false))
            } ?? ""
        case .text, .autoOff: return ""
        }
    }
}

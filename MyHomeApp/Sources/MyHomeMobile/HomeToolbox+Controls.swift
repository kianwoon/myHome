import BriturnCloud
import Foundation
import HomeAgent
import TuyaCloud

/// The deeper controls: any writable datapoint of a device, and a light
/// group's brightness, white temperature and colour. Like the power path,
/// every result is a short JSON fact (status tokens, names, numbers) and
/// writes go through `DeviceModel` / `BriturnModel`, so their confirm flows run.
extension HomeToolbox {
    /// A name resolved to exactly one target, or the JSON result that says why not.
    enum Resolution {
        case target(HomeTarget)
        case reply(String)
    }

    func resolve(_ name: String) -> Resolution {
        let found = targets.find(name: name)
        guard let first = found.first else {
            return .reply(JSONValue.object(["status": .string("not_found"), "target": .string(name)]).jsonText)
        }
        guard found.count == 1 else {
            let candidates = found.map { target -> JSONValue in
                var fields: [String: JSONValue] = ["name": .string(target.name), "kind": .string(target.kind)]
                if case .item(let item) = target, let room = targets.roomName(of: item) { fields["room"] = .string(room) }
                return .object(fields)
            }
            return .reply(JSONValue.object(["status": .string("ambiguous"), "candidates": .array(candidates)]).jsonText)
        }
        return .target(first)
    }

    nonisolated static func status(_ token: String, _ extra: [String: JSONValue] = [:]) -> String {
        JSONValue.object(extra.merging(["status": .string(token)]) { $1 }).jsonText
    }

    // MARK: - describe_controls

    func describeControls(name: String) async -> String {
        switch resolve(name) {
        case .reply(let text): return text
        case .target(.room(let room)):
            let items = room.items.map { JSONValue.object(["name": .string($0.title), "kind": .string(HomeTarget.item($0).kind)]) }
            return Self.status("is_room", ["target": .string(room.displayName), "items": .array(items)])
        case .target(.item(.lights(let group))):
            return JSONValue.object(lightFields(context.briturn.groups.first { $0.id == group.id } ?? group)).jsonText
        case .target(.item(.speaker(let record))):
            return Self.status("no_controls", ["target": .string(record.name)])
        case .target(.item(.cast(let record))):
            return Self.status("no_controls", ["target": .string(record.name)])
        case .target(.item(.device(let row))):
            guard row.online != false else { return Self.status("offline", ["target": .string(row.device.name)]) }
            guard let model = context.deviceModel(row) else { return Self.status("no_controls") }
            if model.dpValues.isEmpty { await model.load() }
            let controls = model.writableDatapoints.filter { $0.kind != .text }.map { controlJSON($0, model) }
            guard !controls.isEmpty else { return Self.status("no_controls", ["target": .string(row.device.name)]) }
            return JSONValue.object(["target": .string(row.device.name), "kind": .string("device"),
                                     "controls": .array(controls)]).jsonText
        }
    }

    private func controlJSON(_ control: DatapointControl, _ model: DeviceModel) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(control.dpId), "label": .string(control.label)]
        let current = model.dpValues[control.dpId]
        switch control.kind {
        case .boolean:
            fields["kind"] = .string("boolean")
            if let flag = current?.boolValue { fields["value"] = .bool(flag) }
        case .choice(let options):
            fields["kind"] = .string("enum")
            fields["options"] = .array(options.map {
                .object(["value": .string($0), "label": .string(TuyaDPSpec.readable($0))])
            })
            if let text = current?.stringValue { fields["value"] = .string(text) }
        case .number(let range):
            fields["kind"] = .string("number")
            fields["min"] = .number(Self.shown(range, range.min))
            fields["max"] = .number(Self.shown(range, range.max))
            fields["step"] = .number(Self.shown(range, range.step))
            if let unit = range.unit { fields["unit"] = .string(unit) }
            if let raw = current?.numberValue { fields["value"] = .number(Self.shown(range, Int(raw.rounded()))) }
        case .text:
            fields["kind"] = .string("text")
        }
        return .object(fields)
    }

    /// A raw value on the displayed scale, free of binary rounding noise.
    static func shown(_ range: TuyaValueRange, _ raw: Int) -> Double {
        let factor = pow(10, Double(range.scale))
        return (range.display(raw) * factor).rounded() / factor
    }

    private func lightFields(_ group: BriturnGroup) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["target": .string(group.title), "kind": .string("lightGroup"),
                                           "online": .bool(!group.controllable.isEmpty)]
        let state = group.representativeState
        if !group.controllable.isEmpty { fields["on"] = .bool(group.isOn) }
        let percent = BriturnControlRange.percent
        func span(_ current: Int?) -> JSONValue {
            var range: [String: JSONValue] = ["min": .number(Double(percent.lowerBound)), "max": .number(Double(percent.upperBound))]
            if let current = current { range["value"] = .number(Double(current)) }
            return .object(range)
        }
        if group.supportsBrightness { fields["brightness"] = span(state?.brightnessPercent) }
        if group.supportsWhite { fields["white_temperature"] = span(state?.cctPercent) }
        if group.supportsColour {
            var colour: [String: JSONValue] = [:]
            if let state = state, state.hasColour { colour["value"] = .string(BriturnColour.hex((state.r, state.g, state.b))) }
            fields["color"] = .object(colour)
        }
        return fields
    }

    // MARK: - set_control

    func setControl(name: String, control: String, value: JSONValue) async -> String {
        let resolved: HomeTarget
        switch resolve(name) {
        case .reply(let text): return text
        case .target(let target): resolved = target
        }
        guard case .item(.device(let row)) = resolved else { return Self.status("not_a_device", ["target": .string(resolved.name)]) }
        guard row.online != false else { return Self.status("offline", ["target": .string(row.device.name)]) }
        guard let model = context.deviceModel(row) else { return Self.status("no_controls") }
        let writable = model.writableDatapoints.filter { $0.kind != .text }
        let matches = Self.controls(matching: control, in: writable)
        guard let datapoint = matches.first else {
            return Self.status("unknown_control", ["controls": .array(writable.map(Self.brief))])
        }
        guard matches.count == 1 else {
            return Self.status("ambiguous_control", ["candidates": .array(matches.map(Self.brief))])
        }
        let sent: TuyaJSON
        switch Self.convert(value, for: datapoint) {
        case .failure(let failure): return failure.json
        case .success(let converted): sent = converted
        }
        guard model.busyDp == nil else { return Self.status("busy") }
        await model.set(dpId: datapoint.dpId, value: sent)
        let confirmed = model.errorCode == nil && model.dpValues[datapoint.dpId]?.sameValue(as: sent) == true
        var fields: [String: JSONValue] = ["target": .string(row.device.name), "control": .string(datapoint.label)]
        if let shown = Self.shownValue(sent, for: datapoint) { fields["value"] = shown }
        return Self.status(confirmed ? "done" : (model.errorCode ?? "not_confirmed"), fields)
    }

    private static func brief(_ control: DatapointControl) -> JSONValue {
        .object(["id": .string(control.dpId), "label": .string(control.label)])
    }

    /// The writable controls `text` names: a dp id, else a label, else a code
    /// (case-, accent- and separator-insensitive).
    static func controls(matching text: String, in controls: [DatapointControl]) -> [DatapointControl] {
        let wanted = TuyaControlInput.normalised(text)
        guard !wanted.isEmpty else { return [] }
        if let byId = controls.first(where: { $0.dpId == text.trimmed }) { return [byId] }
        let byLabel = controls.filter { TuyaControlInput.normalised($0.label) == wanted }
        if !byLabel.isEmpty { return byLabel }
        return controls.filter { TuyaControlInput.normalised($0.code) == wanted }
    }

    /// A refusal the model can relay: a status token plus the facts it needs.
    struct Refusal: Error {
        let token: String
        let extra: [String: JSONValue]
        var json: String { HomeToolbox.status(token, extra) }
    }

    /// The raw value to publish for `value` on `datapoint`, or why it cannot be.
    static func convert(_ value: JSONValue, for datapoint: DatapointControl) -> Result<TuyaJSON, Refusal> {
        switch datapoint.kind {
        case .boolean:
            guard case let flag? = value.boolValue else {
                return .failure(Refusal(token: "invalid_value", extra: ["expected": .string("boolean")]))
            }
            return .success(.bool(flag))
        case .choice(let options):
            let text: String
            switch value {
            case .string(let string): text = string
            case .number(let number): text = number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
            default: text = ""
            }
            guard let option = TuyaControlInput.enumOption(text, in: options) else {
                let list = options.map { JSONValue.object(["value": .string($0), "label": .string(TuyaDPSpec.readable($0))]) }
                return .failure(Refusal(token: "unknown_option", extra: ["options": .array(list)]))
            }
            return .success(.string(option))
        case .number(let range):
            guard !isBool(value), let number = value.doubleValue else {
                return .failure(Refusal(token: "invalid_value", extra: ["expected": .string("number")]))
            }
            guard let raw = range.raw(fromDisplay: number) else {
                var bounds: [String: JSONValue] = ["min": .number(shown(range, range.min)), "max": .number(shown(range, range.max))]
                if let unit = range.unit { bounds["unit"] = .string(unit) }
                return .failure(Refusal(token: "out_of_range", extra: bounds))
            }
            return .success(.int(raw))
        case .text:
            return .failure(Refusal(token: "read_only", extra: [:]))
        }
    }

    private static func isBool(_ value: JSONValue) -> Bool {
        if case .bool = value { return true }
        return false
    }

    /// The published value as the model would read it back (displayed scale).
    private static func shownValue(_ sent: TuyaJSON, for datapoint: DatapointControl) -> JSONValue? {
        switch (datapoint.kind, sent) {
        case (_, .bool(let flag)): return .bool(flag)
        case (_, .string(let text)): return .string(text)
        case (.number(let range), .int(let raw)): return .number(shown(range, raw))
        default: return nil
        }
    }

    // MARK: - set_light

    /// What `set_light` was asked for, already parsed and range-checked.
    struct LightRequest: Equatable {
        var brightness: Int?
        var whiteTemperature: Int?
        var colour: BriturnColour.RGB?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.brightness == rhs.brightness && lhs.whiteTemperature == rhs.whiteTemperature
                && lhs.colour?.red == rhs.colour?.red && lhs.colour?.green == rhs.colour?.green
                && lhs.colour?.blue == rhs.colour?.blue
        }

        /// The look change for a light whose current brightness is `current`
        /// (colour and white carry the brightness along, as the sliders do).
        func adjustment(currentBrightness current: Int?) -> BriturnAdjustment? {
            let level = brightness ?? current ?? BriturnControlRange.percent.upperBound
            if let colour = colour { return .colour(colour, brightness: level) }
            if let white = whiteTemperature { return .white(cct: white, brightness: level) }
            return brightness.map(BriturnAdjustment.brightness)
        }

        /// Parses the tool's arguments; the refusal names the bad argument.
        static func parse(brightness: JSONValue?, whiteTemperature: JSONValue?, colour: JSONValue?) -> Result<LightRequest, Refusal> {
            var request = LightRequest()
            let percent = BriturnControlRange.percent
            func percentValue(_ value: JSONValue?, _ argument: String) -> Result<Int?, Refusal> {
                guard let value = value, value != .null else { return .success(nil) }
                guard let number = value.doubleValue, number.isFinite else {
                    return .failure(Refusal(token: "invalid_value", extra: ["argument": .string(argument), "expected": .string("number")]))
                }
                guard number >= Double(percent.lowerBound), number <= Double(percent.upperBound) else {
                    return .failure(Refusal(token: "out_of_range", extra: [
                        "argument": .string(argument), "min": .number(Double(percent.lowerBound)),
                        "max": .number(Double(percent.upperBound))]))
                }
                return .success(Int(number.rounded()))
            }
            switch percentValue(brightness, "brightness") {
            case .failure(let failure): return .failure(failure)
            case .success(let level): request.brightness = level
            }
            switch percentValue(whiteTemperature, "white_temperature") {
            case .failure(let failure): return .failure(failure)
            case .success(let level): request.whiteTemperature = level
            }
            if let given = colour, given != .null {
                guard let text = given.stringValue, let rgb = BriturnColour.parse(text) else {
                    return .failure(Refusal(token: "invalid_color", extra: ["expected": .string("hex or r,g,b")]))
                }
                request.colour = rgb
            }
            if request.colour != nil, request.whiteTemperature != nil { return .failure(Refusal(token: "conflicting_arguments", extra: [:])) }
            if request.brightness == nil, request.whiteTemperature == nil, request.colour == nil {
                return .failure(Refusal(token: "nothing_to_set", extra: [:]))
            }
            return .success(request)
        }
    }

    func setLight(name: String, brightness: JSONValue?, whiteTemperature: JSONValue?, colour: JSONValue?) async -> String {
        let request: LightRequest
        switch LightRequest.parse(brightness: brightness, whiteTemperature: whiteTemperature, colour: colour) {
        case .failure(let failure): return failure.json
        case .success(let parsed): request = parsed
        }
        let resolved: HomeTarget
        switch resolve(name) {
        case .reply(let text): return text
        case .target(let target): resolved = target
        }
        let groups: [BriturnGroup]
        switch resolved {
        case .item(.lights(let group)): groups = [group]
        case .room(let room): groups = room.groups
        case .item(.device), .item(.speaker), .item(.cast): return Self.status("not_a_light", ["target": .string(resolved.name)])
        }
        let briturn = context.briturn
        var applied = 0, supported = 0
        for stale in groups {
            let group = briturn.groups.first { $0.id == stale.id } ?? stale
            guard let change = request.adjustment(currentBrightness: group.representativeState?.brightnessPercent),
                  !group.controllable.isEmpty, group.controllable.contains(where: { change.isSupported(by: $0) }) else { continue }
            supported += 1
            guard briturn.busyID == nil else { continue }
            if await briturn.adjust(group, change) { applied += 1 }
        }
        var fields: [String: JSONValue] = ["target": .string(resolved.name)]
        if let level = request.brightness { fields["brightness"] = .number(Double(level)) }
        if let level = request.whiteTemperature { fields["white_temperature"] = .number(Double(level)) }
        if let rgb = request.colour { fields["color"] = .string(BriturnColour.hex(rgb)) }
        guard supported > 0 else { return Self.status("unsupported", fields) }
        if applied == supported { return Self.status("done", fields) }
        if applied == 0 { return Self.status(briturn.errorCode ?? "failed", fields) }
        fields["lightGroupsChanged"] = .number(Double(applied))
        fields["of"] = .number(Double(supported))
        return Self.status("partial", fields)
    }
}

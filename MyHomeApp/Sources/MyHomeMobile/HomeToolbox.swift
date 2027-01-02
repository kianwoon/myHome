import Foundation
import HomeAgent
import HomeReach

/// What the agent's tools and the Siri intents do with the home. Every result
/// is a short JSON fact (status tokens and names), never prose: the model words
/// the answer. Reads and writes go through `HomeContext`, so there is no
/// network logic here.
@MainActor
struct HomeToolbox {
    let context: HomeContext
    /// Told which targets a write was attempted on; the Voice tab shows their tiles under the reply.
    var log: HomeActionLog?

    var targets: HomeTargets { HomeTargets(context: context) }

    // MARK: - Reads

    func listRooms() -> String {
        let rooms = context.rooms.map { room -> JSONValue in
            let counts = context.counts(room.items)
            return .object(["name": .string(room.displayName), "on": .number(Double(counts.on)),
                            "of": .number(Double(counts.total))])
        }
        return JSONValue.array(rooms).jsonText
    }

    func listDevices() -> String {
        let rows = context.allItems.map { item -> JSONValue in
            var fields: [String: JSONValue] = ["name": .string(item.title), "kind": .string(HomeTarget.item(item).kind)]
            if let room = targets.roomName(of: item) { fields["room"] = .string(room) }
            if let on = context.powerIsOn(item) { fields["on"] = .bool(on) }
            // A Tuya device whose value is not live is not "off": say it is unconfirmed so it is never guessed.
            else if case .device = item, context.canSetPower(item) { fields["power"] = .string("unconfirmed") }
            if let online = online(item) { fields["online"] = .bool(online) }
            return .object(fields)
        }
        return JSONValue.array(rows).jsonText
    }

    private func online(_ item: HomeItem) -> Bool? {
        switch item {
        case .speaker(let record): return context.speakers.isReachable(record.id)
        case .cast(let record): return context.casts.isReachable(record.id)
        case .device(let row): return row.online
        case .lights(let group): return group.rows.contains { $0.device.online }
        }
    }

    // MARK: - Power

    /// The fact a `kept_on` result carries so the model words the refusal itself.
    static let keepOnHint = "The user set this to Keep on. It can be turned off from its tile in the app."

    /// The status token of an off that was stopped before anything was sent (`HomeContext.latestKeepOn`).
    static let stopped = "stopped"

    /// How a power request ended; `failed` carries a status token for the model.
    enum PowerOutcome: Equatable {
        case done
        case partial(on: Int, of: Int)
        case failed(String)
        /// An explicit switch-off of one item the user set to Keep on: refused, nothing sent.
        case refusedKeepOn
        /// A room switched off except these Keep-on items (names), which stay on.
        case doneKeeping([String])
    }

    /// Switches one target and reports what really happened (state read back),
    /// since the models ignore a request that is busy, offline or not switchable.
    /// `withLight`: an off that came from a whole room takes a fan's light too.
    func setPower(_ target: HomeTarget, on value: Bool, withLight: Bool = false) async -> PowerOutcome {
        switch target {
        case .item(let item): return await setPower(item, on: value, withLight: withLight)
        case .room(let room): return await setPower(room, on: value)
        }
    }

    private func setPower(_ item: HomeItem, on value: Bool, withLight: Bool) async -> PowerOutcome {
        if !value {
            guard await context.latestKeepOn() else { return .failed(Self.stopped) }
            if context.isKeptOn(item) { return .refusedKeepOn }
        }
        // A Tuya device is never refused up front for being offline: an explicit on or off tries every path
        // (R3) and the outcome says how it ended. Only a switch with no power control is refused.
        if case .speaker(let record) = item, context.speakers.hasFailed(record.id) { return .failed("offline") }
        guard context.canSetPower(item) else { return .failed("no_power_control") }
        // Lights wait for the command in flight (`BriturnModel.set`); anything else refuses a second one.
        if case .lights = item {} else if context.isBusy(item) { return .failed("busy") }
        guard await context.setOn(item, value, powerOnly: !withLight) else { return .refusedKeepOn }
        if case .device(let row) = item {
            if withLight, !value {
                if context.isAllOff(item) { return .done }
                // The fan is off and its light is not, or did not say.
                if context.powerIsOn(item) == false { return .failed("not_confirmed") }
            }
            switch context.deviceModel(row)?.tapResult {
            case .done?: return .done
            case .sentNotConfirmed?: return .failed("not_confirmed")
            case .didNotRespond?: return .failed("no_response")
            case nil: return .failed("busy")
            }
        }
        // Re-read the freshest item (the group's rows change as state arrives).
        let now = context.item(key: item.key).flatMap { context.isOn($0) }
        return now == value ? .done : .failed("not_confirmed")
    }

    private func setPower(_ room: HomeRoom, on value: Bool) async -> PowerOutcome {
        guard context.canSetPower(room) else { return .failed("no_power_control") }
        guard await context.setRoom(room, to: value) else { return .failed(Self.stopped) }
        return roomOutcome(room, on: value)
    }

    /// How a room that was told to switch reads now, with the names of the Keep-on items that an off left on.
    func roomOutcome(_ room: HomeRoom, on value: Bool) -> PowerOutcome {
        let items = context.room(id: room.id)?.items ?? room.items
        // Turning off, the Keep-on items stay on by design: judge the room by the rest.
        let after = value ? items : items.filter { !context.isKeptOn($0) }
        let kept = value ? [] : context.keptNames(items)
        let counts = context.counts(after, powerOnly: value)
        // A device that never confirmed is unknown, not switched: it cannot make the room "done".
        let unknown = context.unknownCount(after, withLight: !value)
        let reached = (value ? counts.on == counts.total : counts.on == 0) && unknown == 0
        if reached { return kept.isEmpty ? .done : .doneKeeping(kept) }
        let moved = value ? counts.on > 0 : counts.on < counts.total
        return moved ? .partial(on: counts.on, of: counts.total + unknown) : .failed("not_confirmed")
    }

    /// The tool's JSON result for a power request.
    func setPowerResult(name: String, on value: Bool) async -> String {
        let first: HomeTarget
        switch resolve(name) {
        case .reply(let text): return text
        case .target(let target): first = target
        }
        var fields: [String: JSONValue] = ["target": .string(first.name), "on": .bool(value)]
        let outcome = await setPower(first, on: value)
        log?.note(first)
        switch outcome {
        case .done: fields["status"] = .string("done")
        case .partial(let on, let total):
            fields["status"] = .string("partial")
            fields["devicesOn"] = .number(Double(on))
            fields["of"] = .number(Double(total))
        case .failed(let reason): fields["status"] = .string(reason)
        case .refusedKeepOn:
            // Nothing was switched. The model words the refusal from these facts.
            fields["status"] = .string("kept_on")
            fields["hint"] = .string(Self.keepOnHint)
        case .doneKeeping(let names):
            fields["status"] = .string("done")
            fields["keptOn"] = .array(names.map(JSONValue.string))
        }
        return JSONValue.object(fields).jsonText
    }
}

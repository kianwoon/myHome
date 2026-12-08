import Foundation
import HomeAgent

/// What the agent's tools and the Siri intents do with the home. Every result
/// is a short JSON fact (status tokens and names), never prose: the model words
/// the answer. Reads and writes go through `HomeContext`, so there is no
/// network logic here.
@MainActor
struct HomeToolbox {
    let context: HomeContext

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
            if let on = context.isOn(item) { fields["on"] = .bool(on) }
            if let online = Self.online(item) { fields["online"] = .bool(online) }
            return .object(fields)
        }
        return JSONValue.array(rows).jsonText
    }

    private static func online(_ item: HomeItem) -> Bool? {
        switch item {
        case .device(let row): return row.online
        case .lights(let group): return group.rows.contains { $0.device.online }
        }
    }

    // MARK: - Power

    /// How a power request ended; `failed` carries a status token for the model.
    enum PowerOutcome: Equatable {
        case done
        case partial(on: Int, of: Int)
        case failed(String)
    }

    /// Switches one target and reports what really happened (state read back),
    /// since the models ignore a request that is busy, offline or not switchable.
    func setPower(_ target: HomeTarget, on value: Bool) async -> PowerOutcome {
        switch target {
        case .item(let item): return await setPower(item, on: value)
        case .room(let room): return await setPower(room, on: value)
        }
    }

    private func setPower(_ item: HomeItem, on value: Bool) async -> PowerOutcome {
        if case .device(let row) = item, row.online == false { return .failed("offline") }
        guard context.isOn(item) != nil else { return .failed("no_power_control") }
        guard !context.isBusy(item) else { return .failed("busy") }
        await context.setOn(item, value)
        // Re-read the freshest item (the group's rows change as state arrives).
        let now = context.item(key: item.key).flatMap { context.isOn($0) }
        return now == value ? .done : .failed("not_confirmed")
    }

    private func setPower(_ room: HomeRoom, on value: Bool) async -> PowerOutcome {
        guard context.canSwitch(room) else { return .failed("no_power_control") }
        await context.setRoom(room, to: value)
        let counts = context.counts(context.room(id: room.id)?.items ?? room.items)
        let reached = value ? counts.on == counts.total : counts.on == 0
        if reached { return .done }
        let moved = value ? counts.on > 0 : counts.on < counts.total
        return moved ? .partial(on: counts.on, of: counts.total) : .failed("not_confirmed")
    }

    /// The tool's JSON result for a power request.
    func setPowerResult(name: String, on value: Bool) async -> String {
        let found = targets.find(name: name)
        guard let first = found.first else {
            return JSONValue.object(["status": .string("not_found"), "target": .string(name)]).jsonText
        }
        guard found.count == 1 else {
            let candidates = found.map { target -> JSONValue in
                var fields: [String: JSONValue] = ["name": .string(target.name), "kind": .string(target.kind)]
                if case .item(let item) = target, let room = targets.roomName(of: item) { fields["room"] = .string(room) }
                return .object(fields)
            }
            return JSONValue.object(["status": .string("ambiguous"), "candidates": .array(candidates)]).jsonText
        }
        var fields: [String: JSONValue] = ["target": .string(first.name), "on": .bool(value)]
        switch await setPower(first, on: value) {
        case .done: fields["status"] = .string("done")
        case .partial(let on, let total):
            fields["status"] = .string("partial")
            fields["devicesOn"] = .number(Double(on))
            fields["of"] = .number(Double(total))
        case .failed(let reason): fields["status"] = .string(reason)
        }
        return JSONValue.object(fields).jsonText
    }
}

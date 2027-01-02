import BriturnCloud
import Foundation
import HomeReach
import TuyaCloud

/// What a scene still waits for: an item nothing was heard from. For a light group, only its silent lights.
struct SceneSilentItem {
    let item: HomeItem
    /// The silent lights of a group; empty for anything else.
    var lights: Set<String> = []
    /// The rest of the group did answer, so the scene's later steps on it go on.
    var restAnswered = false
    /// The silent lights were sent to and did not take it, unlike lights that were off the network from the start.
    var sentTo = false
    /// Left over from a room that was switched off: a fan's light goes off with it.
    var wholeOff = false
    var key: String { item.key }
}

/// A step kept back until its item answers, or a room step whose silent items are retried one by one.
struct SceneHeldStep {
    let index: Int
    let step: MobileSceneStep
    var waiting: [SceneSilentItem]
    /// How the step went so far; nil while it has not been tried.
    var status: SceneStepStatus?
    /// It went out once already, so it may have landed after all.
    var sent = false
}

/// Which items are worth asking again, whether they are back, and the step sent once more to exactly those.
extension SceneRunner {
    private var briturn: BriturnModel { context.briturn }

    private func isOff(_ action: MobileSceneAction) -> Bool {
        switch action {
        case .power(let on): return !on
        case .light(let look): return look.request.brightness == 0
        default: return false
        }
    }

    // MARK: - Silent?

    /// The items of `target` that never answered `action`. Only silence counts: a refusal, a busy item or one that
    /// cannot do it is final.
    func silentItems(_ target: HomeTarget?, after status: SceneStepStatus, action: MobileSceneAction) -> [SceneSilentItem] {
        switch target {
        case .item(let item)?: return silentItem(item, after: status, action: action).map { [$0] } ?? []
        case .room(let room)?:
            guard case .power(let on) = action else { return [] }
            return (context.room(id: room.id)?.items ?? room.items).compactMap { item in
                guard on || !context.isKeptOn(item) else { return nil }
                var silent = silentItem(item, after: roomMemberStatus(item, on: on), action: action)
                silent?.wholeOff = !on
                return silent
            }
        case nil: return []
        }
    }

    /// Whether a write to a Tuya device of `target` went out without a confirmation.
    func hasUnconfirmedDevice(_ target: HomeTarget?) -> Bool {
        switch target {
        case .item(.device)?: return true
        case .room(let room)?:
            return room.devices.contains { row in
                if case .sentNotConfirmed? = context.deviceModel(row)?.tapResult { return true }
                return false
            }
        default: return false
        }
    }

    /// What a room switch did to one of its items, as far as being heard from goes.
    private func roomMemberStatus(_ item: HomeItem, on: Bool) -> SceneStepStatus {
        switch item {
        case .device(let row):
            if context.powerIsOn(item) == on {
                // Off, but the fan's own light is not, or did not say.
                return on || context.isAllOff(item) ? .done : .unconfirmed
            }
            switch context.deviceModel(row)?.tapResult {
            case .didNotRespond?: return .failed(.noResponse)
            case .sentNotConfirmed?: return .unconfirmed
            case .done?, nil: return .done
            }
        case .speaker(let record):
            return context.speakers.isOn(record.id) == nil ? .failed(.offline) : .done
        case .lights(let group):
            return group.controllable.isEmpty ? .failed(.offline) : .done
        case .cast: return .done
        }
    }

    private func silentItem(_ item: HomeItem, after status: SceneStepStatus, action: MobileSceneAction) -> SceneSilentItem? {
        let offline = status == .failed(.offline), unheard = status == .failed(.noResponse)
        switch item {
        case .device(let row):
            // A device silent for weeks is not one that is starting up.
            let state = context.reach(row)?.state
            guard unheard ? state != .goneQuiet : status == .unconfirmed && state == .notResponding else { return nil }
            return SceneSilentItem(item: item)
        case .speaker:
            return (offline || unheard) && !isOff(action) ? SceneSilentItem(item: item) : nil
        case .lights(let stale):
            let rows = lights(of: stale)
            if unheard { return SceneSilentItem(item: item, lights: Set(rows.map(\.id))) }
            // Off the network already: switching it off has nothing left to do.
            guard offline || status.wasSent, !isOff(action) else { return nil }
            let missing = rows.filter { !$0.isControllable }
            guard !missing.isEmpty else { return nil }
            return SceneSilentItem(item: item, lights: Set(missing.map(\.id)), restAnswered: missing.count < rows.count)
        case .cast: return nil
        }
    }

    /// The group's switchable lights as they are now.
    private func lights(of stale: BriturnGroup) -> [BriturnRow] {
        (briturn.groups.first { $0.id == stale.id } ?? stale).rows.filter(\.canSwitch)
    }

    // MARK: - Back?

    /// The keys of the items a command would reach now. Reads only.
    func reachable(_ items: [SceneSilentItem]) async -> Set<String> {
        async let speakers = answeringSpeakers(items)
        async let others = reachableDevices(items)
        return await speakers.union(others)
    }

    private func answeringSpeakers(_ items: [SceneSilentItem]) async -> Set<String> {
        let speakers = context.speakers
        // At the same time: one that is still off can take its whole timeout.
        return await withTaskGroup(of: String?.self) { group in
            for silent in items {
                guard case .speaker(let record) = silent.item else { continue }
                let id = record.id, key = silent.key
                group.addTask { @MainActor in await speakers.answersNow(id) ? key : nil }
            }
            var up = Set<String>()
            for await key in group { if let key { up.insert(key) } }
            return up
        }
    }

    private func reachableDevices(_ items: [SceneSilentItem]) async -> Set<String> {
        let others = items.filter { if case .speaker = $0.item { return false } else { return true } }
        guard !others.isEmpty else { return [] }
        let rows = others.compactMap { silent -> DeviceRow? in if case .device(let row) = silent.item { return row } else { return nil } }
        if !rows.isEmpty { await context.tuyaBLE?.refreshNearby(devices: rows.map(\.device)) }
        // Which devices and lights the clouds call online.
        await context.refresh()
        var up = Set<String>()
        for silent in others where !Task.isCancelled {
            switch silent.item {
            case .device(let row):
                guard let model = context.deviceModel(row) else { continue }
                await model.load()
                if model.reach.state.isReady || model.reach.state == .nearby { up.insert(silent.key) }
            case .lights(let group):
                if lights(of: group).contains(where: { silent.lights.contains($0.id) && $0.isControllable }) { up.insert(silent.key) }
            case .speaker, .cast: break
            }
        }
        return up
    }

    // MARK: - Again

    /// Runs `action` on the item that is back. `status` is nil when nothing of it was back after all;
    /// `still` is what of it remains silent. Lights in `behind` still miss an earlier step, so they wait.
    func retry(_ silent: SceneSilentItem, action: MobileSceneAction, sent: Bool, behind: Set<String>,
               toolbox: HomeToolbox) async -> (status: SceneStepStatus?, still: SceneSilentItem?) {
        let item = context.item(key: silent.key) ?? silent.item
        if case .lights(let group) = item {
            let all = lights(of: group)
            let ready = all.filter { silent.lights.contains($0.id) && !behind.contains($0.id) && $0.isControllable }
            if ready.isEmpty { return (nil, silent) }
            if ready.count < all.count { return await retryLights(ready, of: silent, action: action, sent: sent) }
        } else if sent, silent.wholeOff ? context.isAllOff(item) : alreadyShows(item, action) {
            return (.done, nil)
        }
        let started = Date()
        let status: SceneStepStatus
        if silent.wholeOff, case .device = item {
            status = self.status(await toolbox.setPower(.item(item), on: false, withLight: true), target: .item(item))
        } else {
            status = await execute(action, on: .item(item), toolbox: toolbox)
        }
        let ended = await settled(item, after: status, action: action, since: started)
        var still = ended.silent.first
        still?.wholeOff = silent.wholeOff
        return (ended.status, still)
    }

    /// The earlier write landed after all (read just now by `reachable`).
    private func alreadyShows(_ item: HomeItem, _ action: MobileSceneAction) -> Bool {
        guard case .device(let row) = item, let model = context.deviceModel(row) else { return false }
        switch action {
        case .power(let on): return model.isOn == on
        case .datapoint(let dpId, let value): return model.reach.state.isReady && model.shows(dpId: dpId, value: value)
        default: return false
        }
    }

    /// Only the lights that were silent: the others took the change already, and may have been changed since.
    private func retryLights(_ ready: [BriturnRow], of silent: SceneSilentItem, action: MobileSceneAction,
                             sent: Bool) async -> (status: SceneStepStatus?, still: SceneSilentItem?) {
        if isOff(action) {
            guard await context.latestKeepOn() else { return (nil, silent) }
            // Set to Keep on since the step first went out: its late lights stay as they are.
            if context.isKeptOn(silent.item) { return (.keptOn(names: [silent.item.title], sent: sent), nil) }
        }
        let started = Date()
        var allTook = true
        var missed = Set<String>()
        for row in ready {
            // Stopped before this light's turn: it was not switched.
            guard !Task.isCancelled else { missed.insert(row.id); continue }
            switch action {
            case .power(let on):
                await briturn.set(row, to: on)
                if briturn.rows.first(where: { $0.id == row.id })?.isOn != on { missed.insert(row.id) }
            case .light(let look):
                guard let change = look.request.adjustment(currentBrightness: row.state?.brightnessPercent), change.isSupported(by: row) else { continue }
                if await !briturn.adjust(row, change) { allTook = false }
            default: return (.failed(.cannotDo), nil)
            }
        }
        missed.formUnion(await briturn.deliveries.unanswered(ready.map(\.id), since: started))
        var still = silent
        still.lights.subtract(ready.map(\.id))
        still.lights.formUnion(missed)
        still.restAnswered = true
        still.sentTo = silent.sentTo || !missed.isEmpty
        if still.lights.isEmpty { return (allTook ? .done : .unconfirmed, nil) }
        return (still.sentTo ? .failed(.noResponse) : allTook ? .done : .unconfirmed, still)
    }
}

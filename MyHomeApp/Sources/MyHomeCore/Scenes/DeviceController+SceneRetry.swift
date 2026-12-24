// baseline-guard:allow new source file, no prior baseline
// A scene does not give up on a device that is still starting up or rejoining
// the network, whatever its type. The step is held, the device is checked (never
// written to) until it can be reached again, and the step then runs once through
// the normal command path. Only silence is retried: a refusal, a command the
// device cannot do or a device that no longer exists is final at once.
import Foundation
import HomeReach

/// One refresh of a cloud's online flags at a time, shared by every device that waits.
@MainActor
final class SceneReachRefresher {
    private var tuya: Task<Void, Never>?
    private var lights: Task<Void, Never>?

    func refreshTuya(_ store: DeviceStore) async {
        if let tuya { return await tuya.value }
        let task = Task {
            async let nearby: Void = store.refreshTuyaNearby()
            await store.refreshCloudStatus(timeout: DeviceStore.statusRequestTimeout)
            await nearby
            tuya = nil
        }
        tuya = task
        await task.value
    }

    func refreshLights(_ store: DeviceStore) async {
        if let lights { return await lights.value }
        let task = Task {
            await store.syncBriturnCloud()
            lights = nil
        }
        lights = task
        await task.value
    }
}

extension DeviceController {
    public var sceneRetrySeconds: Int { config.sceneRetry.windowSeconds }

    /// Speakers are asked before the first step, because a write to one that is starting up only fails. Any other
    /// device is simply tried. A speaker is never waited for to switch it off.
    public func sceneDeviceAnswers(_ deviceId: String, for command: DeviceCommand) async -> Bool {
        guard let device = device(id: deviceId), isSpeaker(device), command != .power(false) else { return true }
        let fresh = store.isKEF(device) ? store.kefFreshness(for: device) == .fresh : store.castFreshness(for: device) == .fresh
        if fresh, speakerIsUp(deviceId) { return true }
        return await Deadline.run(seconds: store.kefConfig.requestTimeout) { @MainActor in await self.speakerAnswers(deviceId) } ?? false
    }

    public func waitForSceneDevices(_ members: [String], since start: Date, sleeper: @escaping SceneSleeper) async -> [String] {
        let retry = config.sceneRetry
        let speakersOnly = members.allSatisfy { device(id: $0).map(isSpeaker) ?? false }
        let limit = max(DeviceStore.statusRequestTimeout, store.kefConfig.requestTimeout)
        var reachable: [String] = []
        var tries = 0
        let answered = await retry.untilAnswering(every: speakersOnly ? retry.speakerSeconds : retry.deviceSeconds, since: start, sleep: { seconds in
            await sleeper(seconds)
            try Task.checkCancellation()
        }, answers: {
            tries += 1
            reachable = await Deadline.run(seconds: limit) { @MainActor in await self.reachableNow(members) } ?? []
            return !reachable.isEmpty
        })
        AppLog.control.notice("MyHome: scene retry wait ids=\(members.joined(separator: ","), privacy: .public) reachable=\(reachable.count, privacy: .public) tries=\(tries, privacy: .public) since=\(Int(Date().timeIntervalSince(start)), privacy: .public)s")
        return answered ? reachable : []
    }

    public func retrySceneStep(_ command: DeviceCommand, deviceId: String, after previous: SceneStepReport, reachable: [String],
                               origin: CommandOrigin) async -> SceneStepReport {
        let ids = previous.unanswered.filter(reachable.contains)
        var toSend: [String] = []
        for id in ids {
            // The earlier write may have landed after all.
            if previous.attempted, await alreadyShows(command, deviceId: id) { continue }
            toSend.append(id)
        }
        let sent = toSend.isEmpty ? SceneStepReport(status: .done, deviceName: previous.deviceName)
            : await runSceneStep(command, on: toSend, deviceId: deviceId, origin: origin)
        var report = sent
        report.unanswered = previous.unanswered.filter { !ids.contains($0) || sent.unanswered.contains($0) }
        report.partlyAnswered = previous.partlyAnswered || report.unanswered.count < previous.unanswered.count
        report.attempted = previous.attempted || sent.attempted
        report.settled = Self.worst([previous.settled, sent.unanswered.isEmpty ? sent.status : sent.settled])
        if report.unanswered.isEmpty {
            report.status = report.settled
        } else if sent.unanswered.isEmpty {
            report.status = previous.status
            report.detail = previous.detail
        }
        return report
    }

    // MARK: - What counts as "nothing answered"

    /// Marks the devices of a finished step that never answered. The status word alone cannot tell: the cloud
    /// keeps an offline device's last value, so a write that went nowhere can read back as "refused".
    func noteUnanswered(_ report: inout SceneStepReport, in result: CommandResult, command: DeviceCommand, ids: [String], since started: Date) {
        guard case .executed = result.disposition, !Task.isCancelled else { return }
        let outcomes = result.outcomes.filter { ids.contains($0.device.id) }
        let silent = outcomes.filter { neverAnswered($0, command: command, since: started) }
        guard !silent.isEmpty else { return }
        let silentIds = Set(silent.map(\.device.id))
        report.unanswered = silent.map(\.device.id)
        report.partlyAnswered = silent.count < outcomes.count
        report.attempted = silent.contains(where: Self.wentOut)
        report.settled = Self.worst(outcomes.filter { !silentIds.contains($0.device.id) }.map { Self.sceneStatus($0.status) })
        switch report.status {
        case .failed(.offline), .failed(.unreachable), .failed(.noResponse): break
        default: report.status = .failed(.noResponse)
        }
    }

    private func neverAnswered(_ outcome: DeviceOutcome, command: DeviceCommand, since started: Date) -> Bool {
        if case .unsupported = outcome.status { return false }
        // A command that must not happen twice is only retried when it certainly was not sent.
        guard !Self.wentOut(outcome) || WriteRetryPolicy.isIdempotent(command), let device = device(id: outcome.device.id) else { return false }
        let offline = store.reachability(for: device) == .offline
        // The device's own confirmation makes it reachable; one from a Tuya device with no working path is only the
        // cloud repeating what it was sent.
        if case .confirmed = outcome.status, !(store.isPlainTuya(device) && offline) { return false }
        var unknown = false
        if case .uncertain = outcome.status { unknown = true }
        if store.isPlainTuya(device) {
            // Without an address nothing can be sent, however long the wait; a device silent for days is not starting up.
            guard device.hasAddress, store.reachAssessment(for: device)?.state != .goneQuiet else { return false }
            if unknown || offline { return true }
            if case .rejected = outcome.status {
                // Refused in so many words, or: accepted by the cloud, whose own copy still shows the old value. The
                // second is what a device that dropped off before the cloud noticed looks like.
                return !store.lastSetRejected.contains(device.id) && store.statusViaCloud[device.id] == true
            }
            return store.tuyaReach.records[device.id]?.lastProbeFailedAt.map { $0 >= started } ?? false
        }
        // Known to be off the network before anything was sent: switching it off has nothing left to do.
        if offline, !Self.wentOut(outcome), command == .power(false) { return false }
        return unknown || (offline && !outcome.status.wasSent)
    }

    /// Whether a write was handed to the device. A denied one never was, whatever its count says.
    private static func wentOut(_ outcome: DeviceOutcome) -> Bool {
        if case .denied = outcome.status { return false }
        return outcome.attempts > 0
    }

    // MARK: - Is it back?

    /// The members a command would reach now. Reads only.
    private func reachableNow(_ members: [String]) async -> [String] {
        let devices = members.compactMap { device(id: $0) }
        let hasTuya = devices.contains { store.isPlainTuya($0) }
        let hasLights = devices.contains { store.briturnCloudDevices[$0.id] != nil }
        // A scene target is one device or one group of lights, so this is one refresh, not two in a row.
        if hasTuya { await sceneReach.refreshTuya(store) }
        if hasLights { await sceneReach.refreshLights(store) }
        let up = await withTaskGroup(of: (String, Bool).self) { group in
            for id in members { group.addTask { @MainActor in (id, await self.answersNow(id)) } }
            var up = Set<String>()
            for await (id, answers) in group where answers { up.insert(id) }
            return up
        }
        return members.filter(up.contains)
    }

    private func answersNow(_ id: String) async -> Bool {
        guard let device = device(id: id) else { return false }
        if isSpeaker(device) { return await speakerAnswers(id) }
        if store.isPlainTuya(device) { return await tuyaAnswers(device) }
        // A light: the same rule that lets a command through, plus a real reading. The cloud's kept state of a light it
        // calls offline is not one.
        let reading = await store.readBack(device)
        if case .unavailable = reading { return false }
        if case .briturn(_, via: .cloud) = reading, store.cloudOnline[id] == false { return false }
        return self.device(id: id).map { store.reachability(for: $0) != .offline } ?? false
    }

    /// The device itself answered on the home network, is heard over Bluetooth, or its cloud calls it online.
    private func tuyaAnswers(_ device: Device) async -> Bool {
        if store.cloudOnline[device.id] == true || store.tuyaNearby.contains(device.id) { return true }
        guard case .success(let decoded, viaCloud: false) = await store.fetchStatus(for: device.id) else { return false }
        store.applyStatus(device.id, decoded: decoded, viaCloud: false)
        return true
    }

    private func isSpeaker(_ device: Device) -> Bool { store.isKEF(device) || store.isCast(device) }

    /// One real read; true only when the speaker answered it.
    private func speakerAnswers(_ deviceId: String) async -> Bool {
        guard let device = device(id: deviceId) else { return false }
        if case .unavailable = await store.readBack(device) { return false }
        return speakerIsUp(deviceId)
    }

    /// Reachable, and a KEF also says whether it is on or in standby (it can answer in part while it starts).
    private func speakerIsUp(_ deviceId: String) -> Bool {
        guard let device = device(id: deviceId), store.reachability(for: device) != .offline else { return false }
        return !store.isKEF(device) || store.kefPower(for: device) != nil
    }

    /// Whether the device reads as `command` would leave it.
    private func alreadyShows(_ command: DeviceCommand, deviceId: String) async -> Bool {
        guard let device = device(id: deviceId), case .allowed(let plan) = check(command, on: device) else { return false }
        let store = self.store
        let started = Date()
        guard let reading = await Deadline.run(seconds: config.verifyTimeout, { @MainActor in await store.readBack(device) }) else { return false }
        return compare(CapabilityMap.expectation(for: plan), to: reading, since: started, device: device) == .match
    }
}

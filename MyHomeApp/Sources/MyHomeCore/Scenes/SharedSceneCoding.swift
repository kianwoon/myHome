// A Mac scene to and from the JSON the user's devices share (HomeSync's
// SharedSceneKey layout, which the iPhone and iPad store as it is).
//
// General rule: NOTHING IS LOST. What the Mac cannot run it keeps as it came
// and writes back; what the other apps cannot run is written so that the Mac
// reads its own step again. Reading is forgiving, so one odd step never drops
// a scene.
import Foundation
import HomeSync

/// What converting needs to know about the home. The defaults know nothing beyond the id prefixes.
public struct SharedSceneCoding {
    /// Whether an id is a single Briturn light (the other apps only target whole groups).
    public var isLight: (String) -> Bool
    /// The data point write an action makes on a device; nil when its spec is not known (yet).
    public var datapoint: (SceneAction, String) -> (dpId: String, value: DPSValue)?

    public init(isLight: @escaping (String) -> Bool = { _ in false },
                datapoint: @escaping (SceneAction, String) -> (dpId: String, value: DPSValue)? = { _, _ in nil }) {
        self.isLight = isLight
        self.datapoint = datapoint
    }

    // MARK: Writing

    /// The scene as the sync file carries it: stable bytes, so an unchanged scene never looks edited.
    public func data(_ scene: HomeScene) -> Data? {
        var fields = scene.sharedExtras
        fields[SharedSceneKey.id] = .string(scene.id.uuidString)
        fields[SharedSceneKey.name] = .string(scene.name)
        fields[SharedSceneKey.steps] = .array(scene.steps.map(json))
        if !scene.phrases.isEmpty { fields[SharedSceneKey.phrases] = .array(scene.phrases.map(SyncJSON.string)) }
        if !scene.triggers.isEmpty { fields[SharedSceneKey.triggers] = .array(scene.triggers.compactMap(json)) }
        return SyncJSON.object(fields).stableData
    }

    private func json(_ step: SceneStep) -> SyncJSON {
        let target = step.isWait ? "" : targetKey(step.deviceId)
        let action = step.waitSeconds.map { Self.action(.wait, [SharedSceneKey.seconds: .int($0)]) } ?? json(step.action, deviceId: step.deviceId)
        return .object([SharedSceneKey.id: .string(step.id.uuidString), SharedSceneKey.targetKey: .string(target), SharedSceneKey.action: action])
    }

    /// Weekdays are a set: sorted, or the bytes would differ from one save to the next.
    private func json(_ trigger: SceneTrigger) -> SyncJSON? {
        guard case .object(var fields)? = SyncJSON(encoding: trigger) else { return nil }
        for (key, value) in fields {
            if let days = value.arrayValue { fields[key] = .array(days.sorted { ($0.intValue ?? 0) < ($1.intValue ?? 0) }) }
        }
        return .object(fields)
    }

    private static func action(_ kind: SharedSceneKind, _ fields: [String: SyncJSON]) -> SyncJSON {
        .object(fields.merging([SharedSceneKey.kind: .string(kind.rawValue)]) { _, kind in kind })
    }

    private func json(_ action: SceneAction, deviceId: String) -> SyncJSON {
        switch action {
        case .power(let on): return Self.action(.power, [SharedSceneKey.on: .bool(on)])
        case .input(let input): return Self.action(.input, [SharedSceneKey.input: .string(input)])
        case .volume(let level): return Self.action(.volume, [SharedSceneKey.level: .int(level)])
        case .mute(let muted): return Self.action(.mute, [SharedSceneKey.on: .bool(muted)])
        case .kept(let raw): return raw
        case .datapoint(let dpId, let value): return Self.datapoint(dpId, value)
        case .level(let percent) where SceneStep.groupName(of: deviceId) != nil:
            let look: SyncJSON = .object([SharedSceneKey.kind: .string(SharedSceneKey.brightness), SharedSceneKey.brightness: .int(percent)])
            return Self.action(.light, [SharedSceneKey.look: look])
        case .level, .fanSpeed, .mode, .cover:
            if let write = datapoint(action, deviceId) { return Self.datapoint(write.dpId, write.value) }
            return Self.action(.mac, SyncJSON(encoding: action).map { [SharedSceneKey.action: $0] } ?? [:])
        }
    }

    private static func datapoint(_ dpId: String, _ value: DPSValue) -> SyncJSON {
        action(.datapoint, [SharedSceneKey.dpId: .string(dpId), SharedSceneKey.value: SyncJSON(encoding: value) ?? .null])
    }

    /// The other apps' name for what a Mac step controls. A target that already is one stays as it is.
    func targetKey(_ deviceId: String) -> String {
        if let group = SceneStep.groupName(of: deviceId) { return SharedSceneTarget.lights + SceneStep.groupKey(group) }
        if deviceId.hasPrefix(Self.foreignPrefix) { return String(deviceId.dropFirst(Self.foreignPrefix.count)) }
        if deviceId.isEmpty { return deviceId }
        if deviceId.hasPrefix(KEFProtocol.idPrefix) { return SharedSceneTarget.speaker + deviceId }
        if deviceId.hasPrefix(CastProtocol.idPrefix) { return SharedSceneTarget.cast + deviceId }
        return (isLight(deviceId) ? SharedSceneTarget.macDevice : SharedSceneTarget.tuya) + deviceId
    }

    // MARK: Reading

    /// The shared scene as the Mac holds it; nil when the bytes are not a scene at all.
    public static func scene(from data: Data) -> HomeScene? {
        guard let json = try? JSONDecoder().decode(SyncJSON.self, from: data), var fields = json.objectValue,
              let id = fields.removeValue(forKey: SharedSceneKey.id)?.stringValue.flatMap(UUID.init(uuidString:)) else { return nil }
        let name = fields.removeValue(forKey: SharedSceneKey.name)?.stringValue ?? ""
        let steps = fields.removeValue(forKey: SharedSceneKey.steps)?.arrayValue ?? []
        // Phrases or times this version cannot read stay among the extras, so they are written back.
        let phrases = fields[SharedSceneKey.phrases]?.decoded(as: [String].self)
        if phrases != nil { fields[SharedSceneKey.phrases] = nil }
        let triggers = fields[SharedSceneKey.triggers]?.decoded(as: [SceneTrigger].self)
        if triggers != nil { fields[SharedSceneKey.triggers] = nil }
        return HomeScene(id: id, name: name, phrases: phrases ?? [], steps: steps.compactMap(step), triggers: triggers ?? [],
                         sharedExtras: fields)
    }

    private static func step(_ json: SyncJSON) -> SceneStep? {
        guard json.objectValue != nil else { return nil }
        let id = json[SharedSceneKey.id]?.stringValue.flatMap(UUID.init(uuidString:)) ?? UUID()
        let raw = json[SharedSceneKey.action] ?? .object([:])
        let kind = raw[SharedSceneKey.kind]?.stringValue.flatMap(SharedSceneKind.init)
        if kind == .wait, let seconds = raw[SharedSceneKey.seconds]?.intValue { return .wait(seconds: seconds, id: id) }
        let deviceId = Self.deviceId(json[SharedSceneKey.targetKey]?.stringValue ?? "")
        return SceneStep(id: id, deviceId: deviceId, action: action(raw, kind: kind, deviceId: deviceId) ?? .kept(raw))
    }

    private static func action(_ raw: SyncJSON, kind: SharedSceneKind?, deviceId: String) -> SceneAction? {
        switch kind {
        case .power: return raw[SharedSceneKey.on]?.boolValue.map(SceneAction.power)
        case .input: return raw[SharedSceneKey.input]?.stringValue.map(SceneAction.input)
        case .volume: return raw[SharedSceneKey.level]?.intValue.map(SceneAction.volume)
        case .mute: return raw[SharedSceneKey.on]?.boolValue.map(SceneAction.mute)
        case .datapoint:
            guard let dpId = raw[SharedSceneKey.dpId]?.stringValue,
                  let value = raw[SharedSceneKey.value]?.decoded(as: DPSValue.self) else { return nil }
            return .datapoint(dpId: dpId, value: value)
        case .light:
            // Only plain brightness has a Mac step; white and colour are kept.
            guard SceneStep.groupName(of: deviceId) != nil, let look = raw[SharedSceneKey.look],
                  look[SharedSceneKey.kind]?.stringValue == SharedSceneKey.brightness else { return nil }
            return look[SharedSceneKey.brightness]?.intValue.map(SceneAction.level)
        case .mac: return raw[SharedSceneKey.action]?.decoded(as: SceneAction.self)
        case .wait, nil: return nil
        }
    }

    /// Marks a target the Mac has no counterpart for (a whole room, or a kind added later): the shared
    /// name follows it unchanged, so it can never be taken for one of the Mac's own ids.
    static let foreignPrefix = "shared:"

    /// The Mac's id for a shared target.
    static func deviceId(_ targetKey: String) -> String {
        guard !targetKey.isEmpty else { return targetKey }
        func rest(_ prefix: String) -> String? { targetKey.hasPrefix(prefix) ? String(targetKey.dropFirst(prefix.count)) : nil }
        if let group = rest(SharedSceneTarget.lights) { return SceneStep.groupTarget(group) }
        return rest(SharedSceneTarget.tuya) ?? rest(SharedSceneTarget.speaker) ?? rest(SharedSceneTarget.macDevice)
            // "cast:cast:<id>": the Mac's own Cast ids carry the prefix too.
            ?? rest(SharedSceneTarget.cast).flatMap { $0.hasPrefix(CastProtocol.idPrefix) ? $0 : nil }
            ?? foreignPrefix + targetKey
    }

    /// A target the Mac never runs. A whole room is one: a room switched off on the iPhone spares the
    /// Keep on devices, and the Mac has no such list.
    static func isForeign(_ deviceId: String) -> Bool { deviceId.hasPrefix(foreignPrefix) || deviceId.isEmpty }

    /// The room's own name for a "whole room" target; nil for any other.
    static func foreignRoomName(_ deviceId: String) -> String? {
        guard deviceId.hasPrefix(foreignPrefix + SharedSceneTarget.room) else { return nil }
        return deviceId.split(separator: ":").last.map(String.init)
    }
}

extension DeviceController {
    /// Converts scenes with what this home's devices declare.
    public var sharedSceneCoding: SharedSceneCoding {
        SharedSceneCoding(
            isLight: { [weak self] id in self?.device(id: id).map { self?.store.isBriturn($0) ?? false } ?? false },
            datapoint: { [weak self] action, id in
                guard let self, let device = self.device(id: id), let command = action.command,
                      case .success(.tuya(let dpId, let value)) = CapabilityMap.plan(command, for: self.profile(for: device)) else { return nil }
                return (dpId, value)
            })
    }

    /// A step in the Mac's own words: "open" for a curtain step the iPhone saved as a data point.
    /// The step's own action when there is no such wording.
    public func shownAction(for step: SceneStep) -> SceneAction {
        guard case .datapoint(let dpId, let value) = step.action, let device = device(id: step.deviceId) else { return step.action }
        return CapabilityMap.everydayCommand(for: .tuya(dpId: dpId, value: value), profile: profile(for: device))
            .flatMap(SceneAction.init) ?? step.action
    }

    /// False for a step that is only kept here for the user's other devices.
    public func canRun(_ step: SceneStep) -> Bool {
        step.isWait || (step.action.command != nil && !SharedSceneCoding.isForeign(step.deviceId))
    }
}

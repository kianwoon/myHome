// baseline-guard:allow new source file, no prior baseline
// The local log habit learning reads: every device command the household sent
// by hand (device id or group target, command, origin, time). A bounded JSON
// file in Application Support/MyHome, next to the household notes. The raw log
// stays local (never sent to a bridge or the network); only the mined routine
// summaries are shown to the housekeeper model, through its list_scenes tool.
import Combine
import Foundation

/// Codable mirror of DeviceCommand (the enum itself is not Codable). An
/// unknown `kind` (a file written by a newer build) decodes to nil, so that
/// entry is skipped instead of failing the whole file.
public struct HabitCommandRecord: Codable, Equatable, Hashable, Sendable {
    public let kind: String
    public let number: Int?
    public let text: String?
    public let rgb: RGB?

    public init(kind: String, number: Int? = nil, text: String? = nil, rgb: RGB? = nil) {
        self.kind = kind
        self.number = number
        self.text = text
        self.rgb = rgb
    }

    public init(_ command: DeviceCommand) {
        switch command {
        case .power(let on): self.init(kind: "power", number: on ? 1 : 0)
        case .level(let value): self.init(kind: "level", number: value)
        case .color(let rgb): self.init(kind: "color", rgb: rgb)
        case .colorTemperature(let value): self.init(kind: "colorTemperature", number: value)
        case .mode(let value): self.init(kind: "mode", text: value)
        case .fanSpeed(let value): self.init(kind: "fanSpeed", number: value)
        case .cover(let action): self.init(kind: "cover", text: action.rawValue)
        case .play(let station): self.init(kind: "play", text: station)
        case .playback(let action): self.init(kind: "playback", text: action.rawValue)
        case .volume(let value): self.init(kind: "volume", number: value)
        case .mute(let on): self.init(kind: "mute", number: on ? 1 : 0)
        case .input(let name): self.init(kind: "input", text: name)
        // Only scenes send these, and scene runs are not logged; it reads back as nothing.
        case .datapoint(let dpId, _): self.init(kind: "datapoint", text: dpId)
        }
    }

    public var command: DeviceCommand? {
        switch kind {
        case "power": return number.map { .power($0 != 0) }
        case "level": return number.map { .level($0) }
        case "color": return rgb.map { .color($0) }
        case "colorTemperature": return number.map { .colorTemperature($0) }
        case "mode": return text.map { .mode($0) }
        case "fanSpeed": return number.map { .fanSpeed($0) }
        case "cover": return text.flatMap(CoverAction.init(rawValue:)).map { .cover($0) }
        case "play": return text.map { .play($0) }
        case "playback": return text.flatMap(PlaybackAction.init(rawValue:)).map { .playback($0) }
        case "volume": return number.map { .volume($0) }
        case "mute": return number.map { .mute($0 != 0) }
        case "input": return text.map { .input($0) }
        default: return nil
        }
    }
}

/// One sent command. `deviceId` is a device id, or the scene-style group target
/// (`SceneStep.groupTarget`) when a whole Briturn group was written at once.
public struct LoggedCommand: Codable, Equatable, Sendable {
    public let deviceId: String
    public let record: HabitCommandRecord
    public let origin: CommandOrigin
    public let timestamp: Date

    public init(deviceId: String, command: DeviceCommand, origin: CommandOrigin, timestamp: Date) {
        self.deviceId = deviceId
        self.record = HabitCommandRecord(command)
        self.origin = origin
        self.timestamp = timestamp
    }

    public var command: DeviceCommand? { record.command }
}

/// Decodes an array, skipping entries that no longer parse.
private struct LossyEntries: Decodable {
    let entries: [LoggedCommand]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var list: [LoggedCommand] = []
        while !container.isAtEnd {
            if let entry = try? container.decode(LoggedCommand.self) {
                if entry.command != nil { list.append(entry) }
            } else {
                _ = try? container.decode(DiscardedEntry.self)
            }
        }
        entries = list
    }

    private struct DiscardedEntry: Decodable {}
}

@MainActor
public final class CommandLog: ObservableObject {
    @Published public private(set) var entries: [LoggedCommand] = []
    /// Last load/save problem (nil when fine).
    @Published public private(set) var problem: String?
    public let fileURL: URL?
    private let maxEntries: Int
    private let maxAge: TimeInterval
    private let clock: () -> Date

    /// `fileURL` nil = in memory only (tests, or no Application Support).
    public init(fileURL: URL? = CommandLog.defaultFileURL(),
                maxEntries: Int = AppSettings.habitLogMaxEntries(),
                maxAge: TimeInterval = AppSettings.habitLogMaxAge(),
                clock: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        self.maxEntries = max(maxEntries, 1)
        self.maxAge = maxAge
        self.clock = clock
        load()
        if prune() { save() }
    }

    public nonisolated static func defaultFileURL() -> URL? {
        AppDataDirectory.current?.appendingPathComponent(AppSettings.habitLogFileName)
    }

    public func append(_ entry: LoggedCommand) {
        entries.append(entry)
        entries.sort { $0.timestamp < $1.timestamp }
        prune()
        save()
    }

    /// Forget everything (a Settings "clear history" button).
    public func clear() {
        entries = []
        save()
    }

    /// Drops entries older than `maxAge` and the oldest beyond `maxEntries`.
    @discardableResult
    private func prune() -> Bool {
        let before = entries.count
        let cutoff = clock().addingTimeInterval(-maxAge)
        entries.removeAll { $0.timestamp < cutoff }
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        return entries.count != before
    }

    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode(LossyEntries.self, from: Data(contentsOf: fileURL)).entries
                .sorted { $0.timestamp < $1.timestamp }
            problem = nil
        } catch {
            problem = "The habit history could not be read: \(error.localizedDescription)"
            AppLog.assistant.error("habit log load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func save() {
        guard let fileURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
            // allow-hardcode: owner-only file permissions for personal usage history.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            problem = nil
        } catch {
            problem = "The habit history could not be saved: \(error.localizedDescription)"
            AppLog.assistant.error("habit log save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Task-local switch: work done inside `HabitRecorder.suppressed { }` is not
/// the household's own doing (a scene run, an undo) and is never recorded.
public enum HabitSuppression {
    @TaskLocal public static var active = false
}

/// The recording seam. DeviceController calls `recordSent` once per executed
/// request; UI paths that bypass the controller may call `record` directly.
@MainActor
public final class HabitRecorder {
    public let log: CommandLog
    private let isEnabled: () -> Bool
    private let clock: () -> Date

    public init(log: CommandLog, isEnabled: @escaping () -> Bool = { AppSettings.habitLearningEnabled() },
                clock: @escaping () -> Date = Date.init) {
        self.log = log
        self.isEnabled = isEnabled
        self.clock = clock
    }

    /// Runs `body` with recording off for everything it triggers (child tasks included).
    public nonisolated static func suppressed<T>(_ body: () async throws -> T) async rethrows -> T {
        try await HabitSuppression.$active.withValue(true, operation: body)
    }

    /// Origins that are the household's own doing. `.url` and `.diagnostic` can
    /// be injected by any local process, so they never teach the app a habit.
    public nonisolated static func isLearnable(_ origin: CommandOrigin) -> Bool {
        origin.canConfirm
    }

    /// Records one command that was sent to `deviceId` (a device id or group target).
    public func record(deviceId: String, command: DeviceCommand, origin: CommandOrigin) {
        guard isEnabled(), !HabitSuppression.active, Self.isLearnable(origin) else { return }
        log.append(LoggedCommand(deviceId: deviceId, command: command, origin: origin, timestamp: clock()))
    }

    /// Records what a finished request actually sent: one entry per device whose
    /// write went out (sent and not contradicted), none for refused, failed or
    /// never-attempted devices. A whole Briturn group is one entry under the
    /// group target, which keeps it comparable with scene steps.
    public func recordSent(command: DeviceCommand, resolution: Resolution, origin: CommandOrigin, outcomes: [DeviceOutcome]) {
        let sent = outcomes.filter { $0.status.wasSent }
        guard !sent.isEmpty else { return }
        if case .briturnGroup(let name, _) = resolution {
            record(deviceId: SceneStep.groupTarget(name), command: command, origin: origin)
            return
        }
        for outcome in sent { record(deviceId: outcome.device.id, command: command, origin: origin) }
    }
}

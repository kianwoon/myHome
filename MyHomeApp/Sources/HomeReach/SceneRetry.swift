// A device that was just powered on needs time to start and join the network.
// This is the one "ask again until it answers" rule, shared by the scene
// runners of the Mac and of the iPhone and iPad, so every device type is
// waited for the same way in all three apps.
import Foundation

public struct SceneRetry: Equatable, Sendable {
    /// Seconds between two reads of a speaker (a local request, so it may be frequent).
    public var speakerSeconds: Int
    /// Seconds between two checks of any other device (each may ask the cloud).
    public var deviceSeconds: Int
    /// Seconds after which a device that still does not answer is given up.
    public var windowSeconds: Int

    /// KEF's own help says 30 to 40 s before an LS50 Wireless II shows up on the network; the window leaves room.
    public static let defaults = SceneRetry(speakerSeconds: 5, deviceSeconds: 15, windowSeconds: 90)

    // The first and last keys keep the names they had when only speakers were waited for.
    public static let speakerKey = "speakerWakeRetrySeconds"
    public static let deviceKey = "sceneRetryDeviceSeconds"
    public static let windowKey = "speakerWakeWindowSeconds"
    public static let retryRange = 1...60
    public static let windowRange = 0...300

    public init(speakerSeconds: Int, deviceSeconds: Int, windowSeconds: Int) {
        self.speakerSeconds = speakerSeconds
        self.deviceSeconds = deviceSeconds
        self.windowSeconds = windowSeconds
    }

    public static func fromDefaults(_ store: UserDefaults = .standard) -> SceneRetry {
        func seconds(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(store.object(forKey: key) as? Int ?? fallback, range.lowerBound), range.upperBound)
        }
        return SceneRetry(speakerSeconds: seconds(speakerKey, defaults.speakerSeconds, retryRange),
                          deviceSeconds: seconds(deviceKey, defaults.deviceSeconds, retryRange),
                          windowSeconds: seconds(windowKey, defaults.windowSeconds, windowRange))
    }

    /// Seconds after which Siri is answered even when the scene is still going. iOS ends an App Intent
    /// after 30 s, so the answer has to come before that.
    public static let siriAnswerKey = "sceneSiriAnswerSeconds"
    public static let siriAnswerDefault = 25
    public static let siriAnswerRange = 5...28

    public static func siriAnswerSeconds(_ store: UserDefaults = .standard) -> Int {
        let seconds = store.object(forKey: siriAnswerKey) as? Int ?? siriAnswerDefault
        return min(max(seconds, siriAnswerRange.lowerBound), siriAnswerRange.upperBound)
    }

    /// When a wait that began at `start` gives up.
    public func deadline(from start: Date) -> Date { start.addingTimeInterval(TimeInterval(windowSeconds)) }

    /// True when so much time has passed that the wait must have been interrupted: a locked phone or a sleeping Mac
    /// goes on with it hours later, and nothing may be switched then. One more window is left for a slow last check.
    public func isStale(since start: Date, now: Date = Date()) -> Bool {
        now > deadline(from: start).addingTimeInterval(TimeInterval(windowSeconds))
    }

    /// Pauses `interval` seconds, then calls `answers` (one real check), until it returns true or the window
    /// since `start` is over. The caller has just found the device silent, so the pause comes first. `sleep`
    /// throws when the run was stopped, which ends the wait. Never true once the wait is stale.
    @MainActor
    public func untilAnswering(every interval: Int, since start: Date, now: () -> Date = { Date() },
                               sleep: (Int) async throws -> Void,
                               answers: () async -> Bool) async -> Bool {
        let deadline = deadline(from: start)
        while !Task.isCancelled, now().addingTimeInterval(TimeInterval(interval)) <= deadline {
            do { try await sleep(interval) } catch { return false }
            if isStale(since: start, now: now()) { return false }
            if await answers() { return !Task.isCancelled && !isStale(since: start, now: now()) }
        }
        return false
    }
}

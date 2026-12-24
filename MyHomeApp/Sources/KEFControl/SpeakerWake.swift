// A speaker that was just powered on needs time to start and join the Wi-Fi.
// This is the one "ask again until it answers" loop, shared by the scene
// runners of the Mac and of the iPhone and iPad, so both wait the same way.
import Foundation

public struct SpeakerWake: Equatable, Sendable {
    /// Seconds between two tries.
    public var retrySeconds: Int
    /// Seconds after which the speaker is reported offline.
    public var windowSeconds: Int

    /// KEF's own help says 30 to 40 s before an LS50 Wireless II shows up on the network; the window leaves room.
    public static let defaults = SpeakerWake(retrySeconds: 5, windowSeconds: 90)

    public static let retryKey = "speakerWakeRetrySeconds"
    public static let windowKey = "speakerWakeWindowSeconds"
    public static let retryRange = 1...60
    public static let windowRange = 0...300

    public init(retrySeconds: Int, windowSeconds: Int) {
        self.retrySeconds = retrySeconds
        self.windowSeconds = windowSeconds
    }

    public static func fromDefaults(_ store: UserDefaults = .standard) -> SpeakerWake {
        func seconds(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(store.object(forKey: key) as? Int ?? fallback, range.lowerBound), range.upperBound)
        }
        return SpeakerWake(retrySeconds: seconds(retryKey, defaults.retrySeconds, retryRange),
                           windowSeconds: seconds(windowKey, defaults.windowSeconds, windowRange))
    }

    /// When a wait that began at `start` gives up.
    public func deadline(from start: Date) -> Date { start.addingTimeInterval(TimeInterval(windowSeconds)) }

    /// Calls `answers` (one real read of the speaker) until it returns true or the window since `start`
    /// is over; always tries at least once. `sleep` throws when the run was stopped, which ends the wait.
    @MainActor
    public func untilAnswering(since start: Date, now: () -> Date = { Date() },
                               sleep: (Int) async throws -> Void,
                               answers: () async -> Bool) async -> Bool {
        let deadline = deadline(from: start)
        while !Task.isCancelled {
            if await answers() { return true }
            guard now().addingTimeInterval(TimeInterval(retrySeconds)) <= deadline else { return false }
            do { try await sleep(retrySeconds) } catch { return false }
        }
        return false
    }
}

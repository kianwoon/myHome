// A light command sent over Bluetooth is shown at once, but its real outcome
// comes later. This keeps the newest command of each light with how it ended,
// for a caller (a scene) that must know before it says "done".
import Foundation

@MainActor
public final class LightDeliveries {
    private struct Entry {
        let sequence: Int
        let issued: Date
        /// Whether the light took the command; nil while that is not known.
        var took: Bool?
    }

    private var entries: [String: Entry] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// A command went out. Called only once the send was accepted: one that was not never reports back.
    public func begin(_ id: String, sequence: Int, at issued: Date = Date()) {
        entries[id] = Entry(sequence: sequence, issued: issued)
    }

    /// The final outcome of a command; one that a newer command replaced is ignored.
    public func finish(_ id: String, sequence: Int, took: Bool) {
        guard entries[id]?.sequence == sequence else { return }
        entries[id]?.took = took
        wake()
    }

    /// A newer command is about to go out to these lights: what the older one did no longer matters.
    public func forget(_ ids: [String]) {
        for id in ids { entries[id] = nil }
        wake()
    }

    /// Waits until every command sent to `ids` since `start` has its outcome, then returns the lights that did
    /// not take theirs. Cancelling the task ends the wait; a light still waited for then counts as one of them.
    public func unanswered(_ ids: [String], since start: Date) async -> Set<String> {
        func sent(_ id: String) -> Entry? { entries[id].flatMap { $0.issued >= start ? $0 : nil } }
        while !Task.isCancelled, ids.contains(where: { sent($0).map { $0.took == nil } ?? false }) { await nextChange() }
        return Set(ids.filter { sent($0).map { $0.took != true } ?? false })
    }

    private func nextChange() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiters.append(continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
    }

    private func wake() {
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

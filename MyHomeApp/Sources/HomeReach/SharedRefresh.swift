/// One refresh at a time, shared by everyone who asks while it runs. A caller coming back after the
/// app was suspended replaces it instead: the requests of a suspended refresh are dead, and joining
/// it would hand their failure to a caller who could get a fresh answer.
@MainActor
public final class SharedRefresh {
    private var running: Task<Void, Never>?

    public init() {}

    /// Joins the running refresh, or starts `work`. With `replacing`, a running one is cancelled and
    /// `work` starts in its place; those who joined the old one wait for the new one. `work` must
    /// publish nothing once its task is cancelled.
    public func run(replacing: Bool = false, _ work: @escaping @MainActor () async -> Void) async {
        if replacing {
            running?.cancel()
            running = nil
        }
        var task = running ?? start(work)
        await task.value
        while task.isCancelled, let next = running {
            task = next
            await task.value
        }
    }

    private func start(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let task = Task {
            await work()
            // Cancelled = replaced: `running` is already the new one.
            if !Task.isCancelled { running = nil }
        }
        running = task
        return task
    }
}

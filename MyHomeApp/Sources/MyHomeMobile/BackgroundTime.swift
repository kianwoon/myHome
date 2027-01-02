import UIKit

/// Asks iOS to let the app finish something after it leaves the screen. iOS decides how long that is; when the
/// time is up `onExpiry` runs, and the app is suspended soon after.
@MainActor
final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(onExpiry: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask { [weak self] in
            onExpiry()
            self?.end()
        }
    }

    /// Runs `work` to its end although the app may leave the screen meanwhile. When iOS's time is up the work is
    /// cancelled, so that what is left of it does not happen whenever the app is opened again.
    static func finishing<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let task = Task { await work() }
        let background = BackgroundTime { task.cancel() }
        defer { background.end() }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Gives the time back; safe to call more than once.
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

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

    /// Gives the time back; safe to call more than once.
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

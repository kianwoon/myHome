// baseline-guard:allow new source file, no prior baseline
// Starts the scene scheduler and feeds it the system signals that make its
// timer untrustworthy: waking from sleep (a timer set for 11:30 PM may fire
// late or not at all across sleep) and the clock or timezone changing. The
// scheduler recomputes from the clock on each, so nothing here carries state.
import AppKit
import MyHomeCore

extension AppServices {
    func startSceneScheduler() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduler.systemDidWake() }
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduler.clockDidChange() }
            }
        }
        // Launch catch-up: a trigger missed while the app was closed runs if still inside the grace window.
        scheduler.start()
    }
}

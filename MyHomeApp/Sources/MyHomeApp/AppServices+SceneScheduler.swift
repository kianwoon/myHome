// baseline-guard:allow new source file, no prior baseline
// Starts the scene scheduler and feeds it the system signals that make its
// timer untrustworthy: waking from sleep (a timer set for 11:30 PM may fire
// late or not at all across sleep) and the clock or timezone changing. The
// scheduler recomputes from the clock on each, so nothing here carries state.
import AppKit
import MyHomeCore

extension AppServices {
    func startSceneScheduler() {
        // Wake and launch wait for the network to settle before any catch-up run
        // (the grace window is far longer than the settle delay).
        let settle = AppSettings.sceneTriggerWakeSettle()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
                self?.scheduler.systemDidWake()
            }
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduler.clockDidChange() }
            }
        }
        // Launch catch-up: a trigger missed while the app was closed runs if still inside the grace window.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            self?.scheduler.start()
        }
    }
}

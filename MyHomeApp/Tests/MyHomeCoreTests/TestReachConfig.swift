import Foundation
import HomeReach
@testable import MyHomeCore

/// The reach settings every test store is built with (the app reads its own from Info.plist; a test
/// has no bundle, and a store without settings reads every Tuya power as unknown, on purpose).
enum TestReach {
    static let config: ReachConfig = {
        // swiftlint:disable:next force_try
        let settings = try! ReachSettings(nearbyHoldSeconds: 300, bluetoothValueFreshSeconds: 600, quietAfterDays: 30,
                                          tapBudgetSeconds: 20, lanFreshSeconds: 600)
        return ReachConfig(settings: settings, confirmReadDelaySeconds: 0.01, confirmReadAttempts: 2)
    }()
}

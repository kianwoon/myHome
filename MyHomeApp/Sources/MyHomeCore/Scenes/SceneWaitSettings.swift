// baseline-guard:allow new source file, no prior baseline
// Config for a scene's "Wait" step: the length a new wait starts with and the
// longest one a scene may hold. Same pattern as the control settings: named
// defaults and one clamp, so nothing in the scene code reads a bare number.
import Foundation

public extension AppSettings {
    /// A new "Wait" step starts at this many seconds.
    static let defaultSceneWaitSeconds = 20
    /// One wait lasts at least a second and at most 10 minutes.
    static let sceneWaitSecondsRange = 1...600

    /// `seconds` held to `sceneWaitSecondsRange` (saving, editing and running all use this).
    static func clampedSceneWait(_ seconds: Int) -> Int {
        min(max(seconds, sceneWaitSecondsRange.lowerBound), sceneWaitSecondsRange.upperBound)
    }
}

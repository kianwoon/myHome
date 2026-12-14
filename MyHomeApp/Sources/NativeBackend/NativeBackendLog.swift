import Foundation
import os

/// The native backend's logger: the host app's bundle identifier as subsystem
/// (the process name when the host has none, e.g. tests), category `bridge`.
/// Never log local keys, tokens or dps values.
enum NativeBackendLog {
    static let subsystem = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName

    static let set = Logger(subsystem: subsystem, category: "bridge")
}

import Foundation
import os

/// The BLE transport's logger: the host app's bundle identifier as subsystem
/// (the process name when the host has none, e.g. tests), category `ble`, as
/// the desktop's `AppLog.ble` was. Never log keys or full payloads (see BLEWire.hexPrefix).
enum BLELog {
    static let subsystem = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName

    static let ble = Logger(subsystem: subsystem, category: "ble")
}

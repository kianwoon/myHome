import Foundation

/// Where the roster and the other per-user files live (bridge.py
/// _default_base_dir for a bundled app): the override variable wins, otherwise
/// a folder under the user's home. Both come from `DataDirectoryConfig`.
public enum DataDirectory {
    /// Owner-only permissions for the directory and files created here.
    static let directoryMode: mode_t = 0o700
    static let fileMode: mode_t = 0o600

    public static func resolve(_ config: DataDirectoryConfig,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL {
        if let override = environment[config.overrideVariable], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return config.homeRelativeComponents.reduce(home) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    /// Creates the directory (and parents) owner-only when it is missing.
    static func ensureExists(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: Int(directoryMode)])
    }
}

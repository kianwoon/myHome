import Foundation
import NativeBackend

/// The writable per-user directory the app keeps its files in (devices.json via
/// the native bridge, habit logs, notes, diagnostics). It is the native config's
/// data directory: the override environment variable the config names, else the
/// home-relative path the config lists. The bundle is read-only and relocatable,
/// so nothing is written inside it.
public enum AppDataDirectory {
    /// The directory for the shipped config, created on first use; nil when the
    /// native config is unavailable (nothing is then written anywhere).
    public static let current: URL? = resolve()

    static func resolve(bundle: Bundle = .main,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let config = HomeBridgeFactory.nativeConfig(bundle: bundle, environment: environment) else { return nil }
        let directory = DataDirectory.resolve(config.backend.dataDirectory, environment: environment)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

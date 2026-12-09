import Foundation
import TuyaBLE
import TuyaLocal

/// Every tunable of the native backend in one Codable value. Nothing here has
/// a built-in default: the host decodes it from its own configuration
/// (milestone E), so a missing field is a decode failure, never a silent
/// literal. The bridge's defaults (bridge.py, lan_recovery.py, local_health.py)
/// are recorded in the tests' fixture config, not in source.
public struct NativeBackendConfig: Sendable, Codable, Equatable {
    public var dataDirectory: DataDirectoryConfig
    public var exchange: ExchangeConfig
    public var local: TuyaLocalConfig
    public var recovery: LANRecoveryConfig
    public var health: LocalHealthConfig
    public var discovery: TuyaDiscoveryConfig
    /// Bluetooth-first control of Tuya devices (a nearby device is written over Bluetooth LE
    /// before the local and cloud paths). Optional: absent means Bluetooth is not used.
    public var tuyaBLE: TuyaBLERouterConfig?

    public init(dataDirectory: DataDirectoryConfig, exchange: ExchangeConfig, local: TuyaLocalConfig,
                recovery: LANRecoveryConfig, health: LocalHealthConfig, discovery: TuyaDiscoveryConfig,
                tuyaBLE: TuyaBLERouterConfig? = nil) {
        self.tuyaBLE = tuyaBLE
        self.dataDirectory = dataDirectory
        self.exchange = exchange
        self.local = local
        self.recovery = recovery
        self.health = health
        self.discovery = discovery
    }
}

/// Where the roster lives (bridge.py _default_base_dir for a bundled app).
public struct DataDirectoryConfig: Sendable, Codable, Equatable {
    /// Environment variable that overrides the directory outright.
    public var overrideVariable: String
    /// Path components under the user's home directory when it is not set.
    public var homeRelativeComponents: [String]
    /// Roster file name inside the directory.
    public var rosterFileName: String

    public init(overrideVariable: String, homeRelativeComponents: [String], rosterFileName: String) {
        self.overrideVariable = overrideVariable
        self.homeRelativeComponents = homeRelativeComponents
        self.rosterFileName = rosterFileName
    }
}

public struct ExchangeConfig: Sendable, Codable, Equatable {
    /// Exchanges allowed on the wire at once (bridge.py _WORKER_SEM).
    public var maxConcurrentExchanges: Int

    public init(maxConcurrentExchanges: Int) {
        self.maxConcurrentExchanges = maxConcurrentExchanges
    }
}

/// lan_recovery.py CONFIG.
public struct LANRecoveryConfig: Sendable, Codable, Equatable {
    /// tinytuya error numbers that mean "could not reach the address at all".
    public var connectErrors: [String]
    /// Executable that resolves a bare command name on PATH, run as
    /// `launcher <command...>` (the role Python's subprocess PATH lookup plays).
    public var commandLauncher: String
    /// Command that prints the ARP table (executable first, found on PATH).
    public var arpCommand: [String]
    /// Command that prints the interface addresses (subnet for the sweep).
    public var ifconfigCommand: [String]
    /// Seconds a helper command may run before it is abandoned.
    public var commandTimeoutSeconds: Double
    /// A retry after recovery only runs when the failed attempt took no longer.
    public var retryBudgetSeconds: Double
    /// Minimum seconds between two sweeps.
    public var sweepCooldownSeconds: Double
    /// A subnet with more usable hosts than this is never swept.
    public var sweepMaxHosts: Int
    /// Pause between two probe datagrams.
    public var sweepIntervalSeconds: Double
    /// Wait for ARP replies after the last datagram.
    public var sweepSettleSeconds: Double
    /// Closed UDP port the probe datagrams are addressed to.
    public var sweepPort: Int

    public init(connectErrors: [String], commandLauncher: String, arpCommand: [String], ifconfigCommand: [String],
                commandTimeoutSeconds: Double, retryBudgetSeconds: Double, sweepCooldownSeconds: Double,
                sweepMaxHosts: Int, sweepIntervalSeconds: Double, sweepSettleSeconds: Double, sweepPort: Int) {
        self.connectErrors = connectErrors
        self.commandLauncher = commandLauncher
        self.arpCommand = arpCommand
        self.ifconfigCommand = ifconfigCommand
        self.commandTimeoutSeconds = commandTimeoutSeconds
        self.retryBudgetSeconds = retryBudgetSeconds
        self.sweepCooldownSeconds = sweepCooldownSeconds
        self.sweepMaxHosts = sweepMaxHosts
        self.sweepIntervalSeconds = sweepIntervalSeconds
        self.sweepSettleSeconds = sweepSettleSeconds
        self.sweepPort = sweepPort
    }
}

/// local_health.py CONFIG.
public struct LocalHealthConfig: Sendable, Codable, Equatable {
    /// Master switch; false means local is always tried first.
    public var enabled: Bool
    /// tinytuya error numbers that mean "local server wedged".
    public var codes: [String]
    /// Seconds to skip local after the first trigger failure; doubles per repeat.
    public var backoffSeconds: Double
    /// Upper bound for the doubled backoff.
    public var maxBackoffSeconds: Double

    public init(enabled: Bool, codes: [String], backoffSeconds: Double, maxBackoffSeconds: Double) {
        self.enabled = enabled
        self.codes = codes
        self.backoffSeconds = backoffSeconds
        self.maxBackoffSeconds = maxBackoffSeconds
    }
}

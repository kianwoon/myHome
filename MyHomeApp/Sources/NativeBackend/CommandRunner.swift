import Foundation

/// Runs a helper command and returns its standard output ("" on any failure).
public protocol CommandRunning: Sendable {
    func run(_ command: [String], timeoutSeconds: Double) async -> String
}

/// Reads the kernel ARP table (lan_recovery.read_arp). Sends nothing.
public protocol ARPReading: Sendable {
    func readARP() async -> [ARPEntry]
}

public struct CommandARPReader: ARPReading {
    private let runner: CommandRunning
    private let command: [String]
    private let timeoutSeconds: Double

    public init(runner: CommandRunning, command: [String], timeoutSeconds: Double) {
        self.runner = runner
        self.command = command
        self.timeoutSeconds = timeoutSeconds
    }

    public func readARP() async -> [ARPEntry] {
        ARPTable.parse(await runner.run(command, timeoutSeconds: timeoutSeconds))
    }
}

#if os(macOS)
/// `Process`-based runner: `launcher` (from `LANRecoveryConfig.commandLauncher`)
/// resolves the command on PATH, a command that outlives the timeout is
/// terminated, and a launch failure yields "".
public struct ProcessCommandRunner: CommandRunning {
    private let launcher: String

    public init(launcher: String) {
        self.launcher = launcher
    }

    public func run(_ command: [String], timeoutSeconds: Double) async -> String {
        guard !command.isEmpty else { return "" }
        let launcher = self.launcher
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.runBlocking(launcher, command, timeoutSeconds: timeoutSeconds))
            }
        }
    }

    private static func runBlocking(_ launcher: String, _ command: [String], timeoutSeconds: Double) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launcher)
        process.arguments = command
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        timer.cancel()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
#endif

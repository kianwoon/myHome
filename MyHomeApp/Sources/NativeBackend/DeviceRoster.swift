import Darwin
import Foundation
import TuyaCloud

/// The devices.json store, byte-compatible with bridge.py so a rollback to the
/// Python bridge keeps working (load_devices :183, apply_to_disk :197).
///
/// devices.json is shared mutable state: no writer dumps an in-memory copy.
/// Every `update` re-reads the file under a lock, applies only that caller's
/// delta to the fresh list, and writes it back atomically (temp file in the
/// same directory, fsync, rename) with owner-only permissions. Records are kept
/// as ordered JSON, so fields this module has never heard of survive a write.
///
/// The lock is keyed by file path, not by store instance, so two stores on one
/// file serialise. Blocking file I/O is brief (a few KB), so the API is
/// synchronous.
public final class DeviceRoster: @unchecked Sendable {
    public enum RosterError: Error, Equatable {
        /// The file exists but is not a JSON list (or `{"devices": [...]}`).
        case malformed
        case writeFailed(code: Int32)
    }

    public let fileURL: URL
    private let tempPrefix: String
    private let tempSuffix: String

    /// `fileURL` is `directory/<rosterFileName>`.
    public init(directory: URL, fileName: String) {
        self.fileURL = directory.appendingPathComponent(fileName)
        let base = (fileName as NSString).deletingPathExtension
        self.tempPrefix = "." + base + "-"
        let ext = (fileName as NSString).pathExtension
        self.tempSuffix = ext.isEmpty ? "" : "." + ext
    }

    public convenience init(config: DataDirectoryConfig,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.init(directory: DataDirectory.resolve(config, environment: environment),
                  fileName: config.rosterFileName)
    }

    // MARK: - Read

    /// The device records, in file order. A missing file is an empty roster; a
    /// file that is not a roster throws (it is never overwritten).
    public func devices() throws -> [RosterEntry] {
        try PathLocks.shared.withLock(path: fileURL.path) {
            try read().compactMap { $0.objectValue.map(RosterEntry.init) }
        }
    }

    public func entry(id: String) throws -> RosterEntry? {
        try devices().first { $0.id == id }
    }

    // MARK: - Write

    /// Read-modify-write: `mutate` sees the fresh list and may change it in any
    /// way; the result is written back and returned. When `mutate` throws,
    /// nothing is written.
    @discardableResult
    public func update(_ mutate: (inout [TuyaJSON]) throws -> Void) throws -> [RosterEntry] {
        try PathLocks.shared.withLock(path: fileURL.path) {
            var fresh = try read()
            try mutate(&fresh)
            try write(fresh)
            return fresh.compactMap { $0.objectValue.map(RosterEntry.init) }
        }
    }

    /// Sets fields on the record with this id (field-level merge: other fields
    /// of the record, and other records, are untouched). Returns the live
    /// record, or nil when no record has that id.
    @discardableResult
    public func merge(id: String, fields: [String: TuyaJSON]) throws -> RosterEntry? {
        let devices = try update { list in
            for index in list.indices {
                guard case .object(var object) = list[index], object["id"]?.stringValue == id else { continue }
                for name in fields.keys.sorted() { object[name] = fields[name] }
                list[index] = .object(object)
            }
        }
        return devices.first { $0.id == id }
    }

    /// Persists a recovered address (bridge.py _persist_ip).
    @discardableResult
    public func setIP(id: String, ip: String) throws -> RosterEntry? {
        try merge(id: id, fields: ["ip": .string(ip)])
    }

    // MARK: - File

    private func read() throws -> [TuyaJSON] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = FileManager.default.contents(atPath: fileURL.path),
              let document = try? TuyaJSON.parse(data) else { throw RosterError.malformed }
        switch document {
        case .array(let list): return list
        case .object(let wrapper):
            // load_devices accepts {"devices": [...]}; it is written back as a bare list.
            if case .array(let list)? = wrapper["devices"] { return list }
            return []
        default: return []
        }
    }

    private func write(_ list: [TuyaJSON]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try DataDirectory.ensureExists(directory)
        let text = RosterJSON.pretty(.array(list)) + "\n"
        let tempPath = directory.appendingPathComponent(tempPrefix + UUID().uuidString + tempSuffix).path
        let descriptor = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, DataDirectory.fileMode)
        guard descriptor >= 0 else { throw RosterError.writeFailed(code: errno) }
        var failure: Int32 = 0
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count && failure == 0 {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if written < 0 { if errno != EINTR { failure = errno } } else { offset += written }
        }
        // O_CREAT honours the umask; make the mode exact.
        if failure == 0 && fchmod(descriptor, DataDirectory.fileMode) != 0 { failure = errno }
        if failure == 0 && fsync(descriptor) != 0 { failure = errno }
        if close(descriptor) != 0 && failure == 0 { failure = errno }
        if failure == 0 && rename(tempPath, fileURL.path) != 0 { failure = errno }
        if failure != 0 {
            unlink(tempPath)
            throw RosterError.writeFailed(code: failure)
        }
    }
}

/// One lock per file path, shared by every `DeviceRoster` on that path.
final class PathLocks: @unchecked Sendable {
    static let shared = PathLocks()

    private let registry = NSLock()
    private var locks: [String: NSLock] = [:]

    func withLock<T>(path: String, _ body: () throws -> T) rethrows -> T {
        registry.lock()
        let lock: NSLock
        if let existing = locks[path] {
            lock = existing
        } else {
            lock = NSLock()
            locks[path] = lock
        }
        registry.unlock()
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

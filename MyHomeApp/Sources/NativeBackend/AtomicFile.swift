import Darwin
import Foundation

/// Owner-only atomic file replacement: a temp file in the same directory,
/// fsync, rename (bridge.py apply_to_disk, write_credentials, write_appapi_session).
enum AtomicFile {
    /// Writes `text` to `url`. The temp name is `prefix + uuid + suffix`.
    /// A failure removes the temp file and throws `DeviceRoster.RosterError.writeFailed`.
    static func write(_ text: String, to url: URL, tempPrefix: String, tempSuffix: String) throws {
        let directory = url.deletingLastPathComponent()
        try DataDirectory.ensureExists(directory)
        let tempPath = directory.appendingPathComponent(tempPrefix + UUID().uuidString + tempSuffix).path
        let descriptor = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, DataDirectory.fileMode)
        guard descriptor >= 0 else { throw DeviceRoster.RosterError.writeFailed(code: errno) }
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
        if failure == 0 && rename(tempPath, url.path) != 0 { failure = errno }
        if failure != 0 {
            unlink(tempPath)
            throw DeviceRoster.RosterError.writeFailed(code: failure)
        }
    }
}

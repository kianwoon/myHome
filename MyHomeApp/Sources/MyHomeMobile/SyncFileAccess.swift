import Foundation
import HomeSync

/// Unresolved iCloud conflict versions of the sync file, kept to mark resolved after a good write.
final class SyncConflictVersions: @unchecked Sendable {
    let versions: [NSFileVersion]
    init(_ versions: [NSFileVersion]) { self.versions = versions }
}

/// What reading the sync file gave. Anything but `.read` means: keep this device's settings, write nothing.
enum SyncReadOutcome {
    case read(remote: SyncRemote, conflicts: [SyncRemote], conflictVersions: SyncConflictVersions, modified: Date?)
    /// The file (or its placeholder) is in iCloud but not on this device yet; a download was requested.
    case notDownloaded
    case failed
}

/// Coordinated reads and writes of the one sync file inside the chosen folder. The folder URL must already
/// be accessed (`startAccessingSecurityScopedResource`) by the caller. Blocking: call off the main thread.
struct SyncFileAccess: Sendable {
    let folder: URL
    let fileName: String

    var fileURL: URL { folder.appendingPathComponent(fileName) }

    /// iCloud's placeholder for a file that is not downloaded: a hidden `.name.icloud` beside it.
    private var placeholderURL: URL { folder.appendingPathComponent(".\(fileName).icloud") }

    func read() -> SyncReadOutcome {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return .failed }
        if fm.fileExists(atPath: placeholderURL.path) {
            try? fm.startDownloadingUbiquitousItem(at: fileURL)
            return .notDownloaded
        }
        // A missing file is an empty remote only when the folder is readable and there is no placeholder.
        guard fm.fileExists(atPath: fileURL.path) else {
            return .read(remote: .missing, conflicts: [], conflictVersions: SyncConflictVersions([]), modified: nil)
        }
        let values = try? fileURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus != .current {
            try? fm.startDownloadingUbiquitousItem(at: fileURL)
            return .notDownloaded
        }
        var data: Data?
        var modified: Date?
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { url in
            data = try? Data(contentsOf: url)
            modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        guard coordinationError == nil, let bytes = data else { return .failed }
        let conflictVersions = NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []
        let conflicts: [SyncRemote] = conflictVersions.map { version in
            guard let conflictData = try? Data(contentsOf: version.url) else { return .unreadable }
            return SyncRemote.from(data: conflictData)
        }
        return .read(remote: SyncRemote.from(data: bytes), conflicts: conflicts,
                     conflictVersions: SyncConflictVersions(conflictVersions), modified: modified)
    }

    /// Replaces the file, only if nobody changed it since `read` saw it (`expectedModified`, nil = absent).
    /// Conflict versions are marked resolved only after the write went through.
    func write(_ data: Data, expectedModified: Date?, resolving conflicts: SyncConflictVersions) -> Bool {
        var wrote = false
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinationError) { url in
            let current = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard current == expectedModified else { return }
            wrote = (try? data.write(to: url, options: .atomic)) != nil
        }
        guard coordinationError == nil, wrote else { return false }
        resolve(conflicts)
        return true
    }

    /// For a round that needs no write but folded conflict versions into the result.
    func resolve(_ conflicts: SyncConflictVersions) {
        guard !conflicts.versions.isEmpty else { return }
        for version in conflicts.versions { version.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: fileURL)
    }
}

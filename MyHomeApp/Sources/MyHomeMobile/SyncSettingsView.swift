import SwiftUI
import UniformTypeIdentifiers

/// The Sync screen under Accounts: pick the iCloud Drive folder both devices share, see when it last synced
/// (or why it did not), and stop. Stopping keeps everything on this device.
struct SyncSettingsView: View {
    @ObservedObject var engine: HomeSyncEngine
    @State private var picking = false

    var body: some View {
        List {
            GlowSection {
                if let name = engine.folderName {
                    LabeledContent("sync.folder") { Text(name).foregroundStyle(.secondary) }
                    status
                    Button("sync.syncNow") { Task { await engine.sync() } }
                        .disabled(engine.isSyncing)
                    Button("sync.chooseAnother") { picking = true }
                    Button("sync.stop", role: .destructive) { engine.stopSyncing() }
                } else {
                    Button("sync.choose", systemImage: "folder") { picking = true }
                }
            } footer: {
                Text("sync.footer")
            }
        }
        .glowForm()
        .navigationTitle("sync.title")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { engine.chooseFolder($0) }
    }

    /// "Syncing", the last error in plain words, or when it last synced.
    @ViewBuilder private var status: some View {
        if engine.isSyncing {
            Text("sync.syncing").foregroundStyle(.secondary)
        } else if let failure = engine.failure {
            Text(message(failure)).foregroundStyle(.secondary)
        } else if let date = engine.lastSynced {
            let relative = Self.lastSyncedText(date)
            Text("sync.lastSynced \(relative)").foregroundStyle(.secondary)
        } else {
            Text("sync.never").foregroundStyle(.secondary)
        }
    }

    private func message(_ failure: HomeSyncEngine.Failure) -> LocalizedStringKey {
        switch failure {
        case .couldntRead: return "sync.error.read"
        case .folderUnavailable: return "sync.error.folder"
        case .couldntWrite: return "sync.error.write"
        case .waitingForICloud: return "sync.error.waiting"
        }
    }

    /// "now", "6 seconds ago": a sync time never reads as the future ("in 0 seconds").
    private static func lastSyncedText(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        let now = Date()
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

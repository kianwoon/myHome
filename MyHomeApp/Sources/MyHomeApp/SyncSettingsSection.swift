// Settings → General → Sync: pick the iCloud Drive folder the iPhone and iPad
// use, see when it last synced (or why it did not), and stop. The states and
// words are the iPhone's Sync screen's (SyncSettingsView), so keep them equal.
import MyHomeCore
import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject var engine: HomeSyncEngine
    @State private var picking = false

    /// Info.plist: the words per HomeSyncEngine.Failure.
    private static let errorTextsKey = "MyHomeSyncErrorTexts"

    var body: some View {
        Section {
            if let name = engine.folderName {
                LabeledContent("Folder", value: name)
                status
                HStack {
                    Button("Sync now") { Task { await engine.sync() } }
                        .disabled(engine.isSyncing)
                    Button("Choose a different folder") { picking = true }
                    Spacer()
                    Button("Stop syncing", role: .destructive) { engine.stopSyncing() }
                }
            } else {
                Button("Choose iCloud Drive folder", systemImage: "folder") { picking = true }
                if let failure = engine.failure { SettingsResultMessage(.failure(message(failure))) }
            }
        } header: {
            Text("Sync")
        } footer: {
            SettingsFootnote("Pick the same folder on your iPhone, iPad and Mac. The Mac shares scenes and follows the Keep on list.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { engine.chooseFolder($0) }
    }

    /// "Syncing", the last error in plain words, or when it last synced.
    @ViewBuilder private var status: some View {
        if engine.isSyncing {
            SettingsResultMessage(.working("Syncing"))
        } else if let failure = engine.failure {
            SettingsResultMessage(.failure(message(failure)))
        } else if let date = engine.lastSynced {
            SettingsResultMessage(.success("Last synced \(Self.lastSyncedText(date))"))
        } else {
            SettingsResultMessage(.info("Not synced yet"))
        }
    }

    private func message(_ failure: HomeSyncEngine.Failure) -> String {
        let texts = Bundle.main.object(forInfoDictionaryKey: Self.errorTextsKey) as? [String: String]
        return texts?[failure.rawValue] ?? failure.rawValue
    }

    /// "now", "6 seconds ago": a sync time never reads as the future.
    private static func lastSyncedText(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        let now = Date()
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

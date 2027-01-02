// Settings → General → Sync: pick the iCloud Drive folder the iPhone and iPad
// use, see when it last synced (or why it did not), and stop. The states and
// words are the iPhone's Sync screen's (SyncSettingsView), so keep them equal.
import MyHomeCore
import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject var engine: HomeSyncEngine
    @State private var picking = false
    @State private var confirmingStop = false

    /// Info.plist: the words per HomeSyncEngine.Failure.
    private static let errorTextsKey = "MyHomeSyncErrorTexts"

    /// The names of what this Mac leaves on because of the synced Keep on list, and no longer will without it.
    private var keptOn: [String] {
        let controller = AppServices.shared.controller, store = controller.store
        return controller.keepOnSelection(HomeLayout.app.entries(store.homeDevices), devices: \.members).kept.map { store.title(for: $0) }
    }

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
                    Button("Stop syncing", role: .destructive) {
                        if keptOn.isEmpty { engine.stopSyncing() } else { confirmingStop = true }
                    }
                    .confirmationDialog("Stop syncing?", isPresented: $confirmingStop) {
                        Button("Stop Syncing", role: .destructive) { engine.stopSyncing() }
                    } message: {
                        Text("A room off or an off for everything on this Mac will no longer leave these on: \(ListFormatter.localizedString(byJoining: keptOn)). Choosing the folder again brings Keep on back.")
                    }
                }
            } else {
                Button("Choose iCloud Drive folder", systemImage: "folder") { picking = true }
                if let failure = engine.failure { SettingsResultMessage(.failure(message(failure))) }
            }
        } header: {
            Text("Sync")
        } footer: {
            SettingsFootnote("Pick the same folder on your iPhone, iPad and Mac. The Mac shares scenes and follows the Keep on list while it syncs.")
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

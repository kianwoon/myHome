// The Mac's side of the sync with the iPhone and iPad: it shares scenes and
// takes over their Keep on list. The Mac never changes that list, nor holds
// their favourites, rooms and light names, so it reports none of these and the
// engine passes them on as they are.
import Foundation
@_exported import HomeSync

@MainActor
public final class SceneSyncStores: SyncStores {
    private let scenes: SceneStore
    private let controller: DeviceController

    /// `ledger` still holds the Keep on list of the last sync, so it counts from launch.
    public init(scenes: SceneStore, controller: DeviceController, ledger: SyncLedger) {
        self.scenes = scenes
        self.controller = controller
        controller.keepOn = ledger.document.liveKeepOn
    }

    public var syncBackupKeys: [String] { [AppSettings.scenesKey] }

    public func syncState() -> SyncLocalState { SyncLocalState(scenes: scenes.sharedScenes) }

    public func applySynced(_ merged: SyncDocument) {
        controller.keepOn = merged.liveKeepOn
        let changes = merged.sceneChanges
        scenes.applySynced(changes.live, deleted: changes.deleted)
    }
}

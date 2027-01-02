// The Mac's side of the sync with the iPhone and iPad: it shares scenes and
// takes over their Keep on list. The Mac never changes that list, nor holds
// their favourites, rooms and light names, so it reports none of these and the
// engine passes them on as they are.
import Combine
import Foundation
@_exported import HomeSync

@MainActor
public final class SceneSyncStores: SyncStores {
    private let scenes: SceneStore
    private let controller: DeviceController
    private let ledger: SyncLedger
    private var following: AnyCancellable?

    public init(scenes: SceneStore, controller: DeviceController, ledger: SyncLedger) {
        self.scenes = scenes
        self.controller = controller
        self.ledger = ledger
    }

    /// Follows the Keep on list only while `engine` has a folder: the Mac can't change the list, so one left behind
    /// by "Stop syncing" could never be cleared here. The ledger still holds the list of the last sync, so it counts
    /// from launch, and again as soon as a folder is chosen.
    public func follow(_ engine: HomeSyncEngine) {
        following = engine.$folderName.sink { [controller, ledger] folder in
            controller.keepOn = folder == nil ? [] : ledger.document.liveKeepOn
        }
        controller.sync = engine
    }

    public var syncBackupKeys: [String] { [AppSettings.scenesKey] }

    public func syncState() -> SyncLocalState { SyncLocalState(scenes: scenes.sharedScenes) }

    public func applySynced(_ merged: SyncDocument) {
        controller.keepOn = merged.liveKeepOn
        let changes = merged.sceneChanges
        scenes.applySynced(changes.live, deleted: changes.deleted)
    }
}

// The Mac's side of the sync with the iPhone and iPad: scenes only. The file
// also carries their favourites, Keep on, rooms and light names; the Mac has
// no store for those, so it reports none and the engine passes them on as
// they are.
import Foundation
@_exported import HomeSync

@MainActor
public final class SceneSyncStores: SyncStores {
    private let scenes: SceneStore

    public init(scenes: SceneStore) {
        self.scenes = scenes
    }

    public var syncBackupKeys: [String] { [AppSettings.scenesKey] }

    public func syncState() -> SyncLocalState { SyncLocalState(scenes: scenes.sharedScenes) }

    public func applySynced(_ merged: SyncDocument) {
        let changes = merged.sceneChanges
        scenes.applySynced(changes.live, deleted: changes.deleted)
    }
}

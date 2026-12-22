import Foundation
import HomeSync

/// The iPhone and iPad's five synced stores, as the shared sync engine reads and fills them:
/// favorites, Keep on, room assignments, scenes and light names.
@MainActor
final class HomeSyncStores: SyncStores {
    private let favorites: FavoritesStore
    private let keepOn: KeepOnStore
    private let assignments: RoomAssignments
    private let scenes: SceneStore
    private let briturn: BriturnModel

    init(favorites: FavoritesStore, keepOn: KeepOnStore, assignments: RoomAssignments, scenes: SceneStore, briturn: BriturnModel) {
        self.favorites = favorites
        self.keepOn = keepOn
        self.assignments = assignments
        self.scenes = scenes
        self.briturn = briturn
    }

    var syncBackupKeys: [String] {
        [FavoritesStore.defaultsKey, KeepOnStore.defaultsKey, RoomAssignments.defaultsKey, SceneStore.defaultsKey,
         LightAliasStore.defaultsKey]
    }

    func syncState() -> SyncLocalState {
        var sceneJSON: [String: Data] = [:]
        for scene in scenes.scenes { sceneJSON[scene.id.uuidString] = SceneStore.syncJSON(scene) }
        return SyncLocalState(favorites: favorites.keys, keepOn: keepOn.keys, assignments: assignments.byGroup,
                              scenes: sceneJSON, aliases: briturn.aliases)
    }

    func applySynced(_ merged: SyncDocument) {
        favorites.applySynced(merged.liveFavorites)
        keepOn.applySynced(merged.liveKeepOn)
        assignments.applySynced(merged.liveAssignments)
        briturn.applySyncedAliases(merged.liveAliases)
        let changes = merged.sceneChanges
        scenes.applySynced(upserts: changes.live.compactMap { try? JSONDecoder().decode(MobileScene.self, from: $0.json) },
                           deleted: changes.deleted)
    }
}

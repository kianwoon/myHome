// baseline-guard:allow new source file, no prior baseline
// App Intents for scenes: "Run <scene> in MyHome". The entity is a live view
// of the SceneStore; the intent runs the scene through SceneRunner (the same
// path as the spoken phrase and the buttons) and answers with the short outcome.
import AppIntents
import Foundation
import MyHomeCore

@available(macOS 14, *)
struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "MyHome Scene")
    static let defaultQuery = SceneEntityQuery()

    let id: UUID
    let name: String

    init(scene: HomeScene) {
        id = scene.id
        name = scene.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

@available(macOS 14, *)
struct SceneEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [SceneEntity] {
        let wanted = Set(identifiers)
        return AppServices.shared.scenes.scenes.filter { wanted.contains($0.id) }.map(SceneEntity.init(scene:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [SceneEntity] {
        let needle = TextNormalizer.fold(string)
        return AppServices.shared.scenes.scenes
            .filter { needle.isEmpty || TextNormalizer.fold($0.displayName).contains(needle) }
            .map(SceneEntity.init(scene:))
    }

    @MainActor
    func suggestedEntities() async throws -> [SceneEntity] {
        AppServices.shared.scenes.scenes.map(SceneEntity.init(scene:))
    }
}

@available(macOS 14, *)
struct RunSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Scene"
    static let description = IntentDescription("Runs one of your MyHome scenes.")

    @Parameter(title: "Scene")
    var scene: SceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$scene)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = AppServices.shared
        await services.ensureRosterLoaded()
        guard let stored = services.scenes.scene(id: scene.id) else {
            return .result(dialog: IntentDialog(stringLiteral: "That scene no longer exists."))
        }
        // Throws when the answer is no, which ends the intent with nothing run.
        if stored.asksFirst, !stored.deviceSteps.isEmpty {
            try await requestConfirmation(dialog: IntentDialog(stringLiteral: stored.runQuestion))
        }
        // Returns after the first stage: a scene with a wait goes on in the registry.
        let started = await SceneRunRegistry.shared.start(stored, runner: SceneRunner(controller: services.controller), origin: .siri)
        return .result(dialog: IntentDialog(stringLiteral: started.spokenText))
    }
}

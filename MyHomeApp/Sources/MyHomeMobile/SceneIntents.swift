import AppIntents
import Foundation
import HomeReach

/// A scene Siri and Shortcuts can name. The id is the scene's own, so a
/// rename never breaks a saved shortcut.
struct SceneEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "intent.scene.type")
    static var defaultQuery = SceneEntityQuery()

    let id: UUID
    let name: String

    init(_ scene: MobileScene) {
        id = scene.id
        name = scene.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

/// A live view of the shared `SceneStore`; scenes are stored on the device,
/// so nothing has to be loaded or signed in first.
struct SceneEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [SceneEntity] {
        let wanted = Set(identifiers)
        return HomeServices.shared.scenes.scenes.filter { wanted.contains($0.id) }.map(SceneEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [SceneEntity] {
        HomeServices.shared.scenes.scenes.map(SceneEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [SceneEntity] {
        let needle = HomeTargets.fold(string)
        return HomeServices.shared.scenes.scenes
            .filter { needle.isEmpty || HomeTargets.fold($0.displayName).contains(needle) }
            .map(SceneEntity.init)
    }
}

/// "Run <scene>": runs the steps headlessly and answers with the short outcome.
struct RunSceneIntent: AppIntent {
    static var title: LocalizedStringResource = "intent.scene.title"
    static var description = IntentDescription("intent.scene.description")
    static var openAppWhenRun = false

    @Parameter(title: "intent.scene.parameter")
    var scene: SceneEntity

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answerBy = Date().addingTimeInterval(TimeInterval(SceneRetry.siriAnswerSeconds()))
        let services = HomeServices.shared
        guard let stored = services.scenes.scene(id: scene.id) else {
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.scene.gone")))
        }
        // Throws when the answer is no, which ends the intent with nothing run.
        if stored.asksFirst, !stored.steps.isEmpty {
            try await requestConfirmation(dialog: IntentDialog(LocalizedStringResource("scenes.run.confirm \(stored.displayName)")))
        }
        await services.prepareForRequest()
        guard let answer = await services.sceneRuns.runForSiri(stored, answerBy: answerBy) else {
            return .result(dialog: IntentDialog(LocalizedStringResource("intent.scene.busy")))
        }
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

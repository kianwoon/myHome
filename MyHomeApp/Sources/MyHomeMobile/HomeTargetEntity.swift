import AppIntents
import Foundation

/// A device, light group or room Siri and Shortcuts can name. Ids are the
/// `HomeTarget` keys, so the entity and the agent's tools resolve the same way.
struct HomeTargetEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "intent.target.type")
    static var defaultQuery = HomeTargetQuery()

    let id: String
    let name: String
    let kind: String

    init(_ target: HomeTarget) {
        id = target.key
        name = target.name
        kind = target.kind
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: subtitle)
    }

    private var subtitle: LocalizedStringResource {
        switch kind {
        case "room": return "intent.kind.room"
        case "lightGroup": return "intent.kind.lightGroup"
        default: return "intent.kind.device"
        }
    }
}

/// Looks targets up in the shared `HomeServices` models, restoring the
/// sessions headlessly first. Suggestions are everything the home contains.
struct HomeTargetQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [HomeTargetEntity] {
        let targets = await targets()
        return identifiers.compactMap { id in targets.first { $0.key == id }.map(HomeTargetEntity.init) }
    }

    func suggestedEntities() async throws -> [HomeTargetEntity] {
        await targets().map(HomeTargetEntity.init)
    }

    func entities(matching string: String) async throws -> [HomeTargetEntity] {
        let services = HomeServices.shared
        await services.prepareForRequest(refresh: false)
        return await MainActor.run { HomeTargets(context: services.context).find(name: string).map(HomeTargetEntity.init) }
    }

    private func targets() async -> [HomeTarget] {
        let services = HomeServices.shared
        await services.prepareForRequest(refresh: false)
        return await MainActor.run { HomeTargets(context: services.context).all }
    }
}

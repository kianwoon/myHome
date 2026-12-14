import Foundation

/// The items the agent's tools wrote to during one request, in order and without repeats. The Voice
/// tab shows their tiles under the reply. A room stands for the items it holds.
@MainActor
final class HomeActionLog {
    private(set) var keys: [String] = []

    func note(_ target: HomeTarget) {
        switch target {
        case .item(let item): add(item.key)
        case .room(let room): room.items.forEach { add($0.key) }
        }
    }

    private func add(_ key: String) {
        if !keys.contains(key) { keys.append(key) }
    }
}

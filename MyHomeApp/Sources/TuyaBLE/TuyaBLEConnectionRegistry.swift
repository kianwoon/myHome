import Foundation

/// Per-peripheral bookkeeping for the CoreBluetooth transport, kept free of CoreBluetooth so
/// it can be tested: at most one connect attempt or live link per peripheral, and an
/// attempt is only ever released by its owner (identity, not id). Not thread-safe; the
/// transport touches it on its own queue only.
struct TuyaBLEConnectionRegistry<Attempt: AnyObject, Link: AnyObject> {
    private(set) var attempts: [UUID: Attempt] = [:]
    private(set) var links: [UUID: Link] = [:]

    /// Registers a new attempt, or throws `busy` when this peripheral already has an attempt or a link.
    mutating func register(_ attempt: Attempt, for id: UUID) throws {
        guard attempts[id] == nil, links[id] == nil else { throw TuyaBLEError.busy }
        attempts[id] = attempt
    }

    /// Removes `attempt` only if it is still the registered one. True when it was.
    @discardableResult
    mutating func release(_ attempt: Attempt, for id: UUID) -> Bool {
        guard let current = attempts[id], current === attempt else { return false }
        attempts[id] = nil
        return true
    }

    mutating func removeAttempt(for id: UUID) -> Attempt? { attempts.removeValue(forKey: id) }

    mutating func removeAllAttempts() -> [(id: UUID, attempt: Attempt)] {
        let all = attempts.map { (id: $0.key, attempt: $0.value) }
        attempts = [:]
        return all
    }

    /// Stores a link and returns the one it replaced, which the caller must close.
    mutating func install(_ link: Link, for id: UUID) -> Link? {
        let previous = links[id]
        links[id] = link
        return previous
    }

    mutating func removeLink(for id: UUID) -> Link? { links.removeValue(forKey: id) }

    mutating func removeAllLinks() -> [Link] {
        let all = Array(links.values)
        links = [:]
        return all
    }
}

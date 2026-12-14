import BriturnCloud
import Foundation

/// The user's own light names, when each light was last heard, and "Identify" (a light blinks so
/// the user can tell which one it is).
extension BriturnModel {
    // MARK: - Names

    /// `row` carrying the user's own name for it, when there is one.
    func aliased(_ row: BriturnRow) -> BriturnRow {
        var named = row
        named.alias = aliases[row.id]
        return named
    }

    /// The row with this id, carrying its own name.
    func namedRow(id: String) -> BriturnRow? {
        rows.first { $0.id == id }.map(aliased)
    }

    func displayName(of row: BriturnRow) -> String { aliases[row.id] ?? row.device.name }

    /// Gives the light a name of the user's own; an empty (or only blank) name removes it, so the
    /// cloud's name shows again. Recorded in the sync ledger, so a chosen sync folder carries it to
    /// the user's other devices.
    func setAlias(_ name: String, for id: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = aliases
        if trimmed.isEmpty { next.removeValue(forKey: id) } else { next[id] = trimmed }
        guard next != aliases else { return }
        aliases = next
        aliasStore.save(next)
        ledger.noteAlias(lightID: id, name: trimmed.isEmpty ? nil : trimmed)
    }

    /// Takes the merged names from a sync: saved, but not recorded as the user's own change.
    func applySyncedAliases(_ merged: [String: String]) {
        guard merged != aliases else { return }
        aliases = merged
        aliasStore.save(merged)
    }

    // MARK: - Identify

    /// Identify is offered for a light that is reachable and has a known power state, while nothing
    /// else is being sent to it and no other Identify is running.
    func canIdentify(_ row: BriturnRow) -> Bool {
        identifyingID == nil && busyID == nil && row.isControllable && row.isOn != nil
    }

    /// Blinks one light by switching its power back and forth (the same path as its power switch:
    /// Bluetooth when in range, else the cloud) and leaves it as it was: brightness and colour are
    /// never touched, so switching the power back restores them. The pulses run in a task of the
    /// model, so closing the sheet cannot leave the light half way; whatever happens, the last
    /// command sets the original power again.
    func identify(id: String) {
        guard let row = namedRow(id: id), canIdentify(row), let original = row.isOn else { return }
        let blink = GlowTheme.metrics.light
        let pulses = blink.identifyPulses
        let pause = blink.identifyPulseSeconds
        identifyingID = id
        Task { [weak self] in
            await self?.runIdentify(id: id, original: original, pulses: pulses, pause: pause)
        }
    }

    private func runIdentify(id: String, original: Bool, pulses: Int, pause: Double) async {
        defer { identifyingID = nil }
        for _ in 0..<pulses {
            guard let row = rows.first(where: { $0.id == id }) else { return }
            await set(row, to: !original)
            try? await Task.sleep(for: .seconds(pause))
            await restore(id: id, to: original)
            try? await Task.sleep(for: .seconds(pause))
        }
        // The cloud and Bluetooth both answer late: make sure the light ends where it started.
        await restore(id: id, to: original)
        if let row = rows.first(where: { $0.id == id }), row.isOn != original {
            reportCommandUnconfirmed()
        }
    }

    /// Sets the power back to `original`, trying again once when a command was still in flight.
    private func restore(id: String, to original: Bool) async {
        for attempt in 0..<2 {
            guard let row = rows.first(where: { $0.id == id }) else { return }
            if attempt > 0 { try? await Task.sleep(for: .seconds(GlowTheme.metrics.light.identifyPulseSeconds)) }
            await set(row, to: original)
            if rows.first(where: { $0.id == id })?.isOn == original { return }
        }
    }
}

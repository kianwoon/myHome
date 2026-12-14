import BriturnBLE
import Foundation
import RoomFinder

/// "My Room": listens to the Bluetooth adverts of the lights for a moment and opens the room whose
/// light is closest (`RoomFinder`). It only listens to the scan the app already runs while in front
/// (it never connects or writes), and it stops when done, when cancelled (the view left) or when the
/// app leaves the front.
@MainActor
final class MyRoomModel: ObservableObject {
    /// One of the two rooms offered when the signals are too close to call.
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
    }

    enum Notice: Equatable { case nothingHeard, bluetoothUnavailable }

    @Published private(set) var finding = false
    @Published private(set) var notice: Notice?
    /// Set when two rooms are too close to call; the screen asks which one.
    @Published var choices: [Choice] = []

    private var task: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    private var m: GlowTheme.Metrics.MyRoom { GlowTheme.metrics.myRoom }

    /// Whether the button makes sense: there is a Bluetooth route for the lights.
    static func isAvailable(_ context: HomeContext) -> Bool { context.briturn.ble != nil }

    /// Starts a scan; `open` is called with the room's id when one is found (or picked).
    func find(context: HomeContext, open: @escaping (String) -> Void) {
        guard !finding, let ble = context.briturn.ble else { return }
        setNotice(nil)
        choices = []
        finding = true
        task = Task { [weak self] in
            guard let self else { return }
            let result = await self.scan(context: context, ble: ble)
            self.finding = false
            switch result {
            case nil: break
            case .unavailable: self.setNotice(.bluetoothUnavailable)
            case .outcome(.room(let id)): open(id)
            case .outcome(.choose(let ids)):
                self.choices = ids.compactMap { id in context.room(id: id).map { Choice(id: id, name: $0.displayName) } }
            case .outcome(.none): self.setNotice(.nothingHeard)
            }
        }
    }

    /// Stops listening and clears what is showing (the view disappeared, or the app left the front).
    func cancel() {
        task?.cancel()
        task = nil
        finding = false
        choices = []
        setNotice(nil)
    }

    private enum ScanResult { case outcome(RoomFinderOutcome), unavailable }

    /// Waits for the radio, listens for `scanSeconds`, and decides. Nil when cancelled.
    private func scan(context: HomeContext, ble: BriturnBLERoute) async -> ScanResult? {
        let manager = ble.manager
        // The app scans while it is in front and signed in, and only then has lights in rooms to
        // hear; this run only listens to that scan and never starts or stops the radio.
        guard ble.isListening else { return .outcome(.none) }
        guard await radioReady(manager) else { return Task.isCancelled ? nil : .unavailable }

        manager.beginRSSISampling()
        do { try await Task.sleep(for: .seconds(m.scanSeconds)) } catch {
            _ = manager.endRSSISampling()
            return nil
        }
        let heard = manager.endRSSISampling()

        var roomByLight: [String: String] = [:]
        for room in context.rooms {
            for row in room.groups.flatMap(\.rows) {
                for id in ble.bleIDs(for: row.id) { roomByLight[id] = room.id }
            }
        }
        let readings = heard.map { RoomFinderReading(lightID: $0.key, samples: $0.value) }
        let rule = RoomFinderRule(marginDb: m.marginDb, minimumDbm: m.minimumDbm, ceilingDbm: m.ceilingDbm)
        return .outcome(RoomFinder.find(readings: readings, roomByLight: roomByLight, rule: rule))
    }

    /// True once Bluetooth is on, allowed and scanning; false when it is off or not allowed, or
    /// still not up after `radioWaitSeconds` (the first run waits on the permission prompt).
    private func radioReady(_ manager: BLEManager) async -> Bool {
        let deadline = Date().addingTimeInterval(m.radioWaitSeconds)
        while !Task.isCancelled {
            let radio = manager.diagnostics
            if radio.state == .poweredOn && radio.isScanning { return true }
            let blocked = radio.authorization == .denied || radio.authorization == .restricted
                || radio.state == .poweredOff || radio.state == .unauthorized || radio.state == .unsupported
            if blocked || Date() >= deadline { return false }
            do { try await Task.sleep(for: .seconds(m.radioPollSeconds)) } catch { return false }
        }
        return false
    }

    private func setNotice(_ value: Notice?) {
        noticeTask?.cancel()
        notice = value
        guard value != nil else { return }
        noticeTask = Task { [weak self, seconds = m.noticeSeconds] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.notice = nil
        }
    }
}

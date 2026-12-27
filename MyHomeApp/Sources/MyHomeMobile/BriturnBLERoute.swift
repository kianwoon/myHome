import BriturnBLE
import BriturnCloud
import Combine
import Foundation

/// The Bluetooth side of the Briturn lights: heard LEDnetWF adverts are tied to
/// cloud rows by the shared name rule (BLENameMatch), and a row with a recently
/// heard peripheral can be written over Bluetooth (the desktop's
/// `sendBriturnBLE`, via the same BriturnBLE fan-out). Without Bluetooth (off,
/// denied, nothing heard) no row is ever live, so every caller falls through
/// to the cloud exactly as before.
@MainActor
final class BriturnBLERoute {
    let manager: BLEManager
    /// A light counts as in range this long after its last advert.
    private let heardWithin: TimeInterval
    /// A write that reports back later than this was frozen together with the app.
    let longestOutcome: TimeInterval
    /// Row ids that may be matched (rows with a MAC: a no-MAC id ends in a decimal device id).
    private var candidates: [String] = []
    /// Row id -> BLE ids (peripheral UUIDs) whose advert name matched it.
    private var keysByRow: [String: [String]] = [:]
    private var cancellables = Set<AnyCancellable>()
    /// Called after each coalesced batch of adverts (at most about twice a second).
    var onUpdate: (() -> Void)?

    /// `manager` defaults to an idle one: it creates no central (and asks for no permission) until `start()`.
    /// `idleSeconds` / `ackTimeoutSeconds` (nil keeps the library defaults) set the link hold and the write-ack timeout.
    init(heardWithin: TimeInterval, idleSeconds: TimeInterval? = nil, ackTimeoutSeconds: TimeInterval? = nil,
         manager: BLEManager? = nil) {
        let manager = manager ?? BLEManager(startCentral: false)
        manager.configureLink(idleSeconds: idleSeconds, ackTimeoutSeconds: ackTimeoutSeconds)
        self.heardWithin = heardWithin
        longestOutcome = BLEManager.longestOutcome(idleSeconds: idleSeconds, ackTimeoutSeconds: ackTimeoutSeconds)
        self.manager = manager
        manager.advertTick
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.rematch()
                self?.onUpdate?()
            }
            .store(in: &cancellables)
    }

    /// First call creates the central (the system asks for Bluetooth permission).
    func start() {
        scanning = true
        manager.startScanning()
    }

    func stop() {
        scanning = false
        manager.stopScanning()
    }

    /// Set synchronously by start()/stop(); the radio state read below settles on the BLE queue.
    private var scanning = false

    /// Whether the app has asked for scanning (it does while in front and signed in).
    var isListening: Bool { scanning }

    func setCandidates(_ ids: [String]) {
        guard ids != candidates else { return }
        candidates = ids
        rematch()
    }

    /// Re-ties every heard light to a row. Lights go in id order and each claim
    /// is recorded, so lights sharing a name tail spread over the rows sharing it.
    private func rematch() {
        var claimed: [String: [String]] = [:]
        for light in manager.lights.sorted(by: { $0.id < $1.id }) {
            guard let hit = BLENameMatch.match(advertName: light.name, lightID: light.id,
                                               candidates: candidates, claimed: claimed) else { continue }
            claimed[hit.id, default: []].append(light.id)
        }
        keysByRow = claimed
    }

    /// The BLE id to command for `rowID`: a peripheral heard this run, within
    /// `heardWithin`; the strongest signal when several match.
    private func liveKey(for rowID: String, now: Date = Date()) -> String? {
        // Bluetooth off, denied or not scanning (e.g. app in the background): nothing is live,
        // whatever was heard a moment ago, so callers use the cloud as before.
        let radio = manager.diagnostics
        guard scanning, radio.state == .poweredOn, radio.isScanning else { return nil }
        let rssi = Dictionary(manager.lights.map { ($0.id, $0.rssi) }, uniquingKeysWith: { first, _ in first })
        return (keysByRow[rowID] ?? [])
            .filter { key in
                guard manager.hasPeripheral(id: key), let heard = manager.lastAdvert(for: key) else { return false }
                return now.timeIntervalSince(heard) <= heardWithin
            }
            .max { (rssi[$0] ?? Int.min) < (rssi[$1] ?? Int.min) }
    }

    func isLive(_ rowID: String) -> Bool { liveKey(for: rowID) != nil }

    /// Every BLE id whose advert name matched `rowID` (live or not): what "My Room" maps back to a room.
    func bleIDs(for rowID: String) -> [String] { keysByRow[rowID] ?? [] }

    /// Heard lights that no row of the account claims by name: candidates for "Add...".
    var unclaimedLights: [BLELight] {
        let claimed = Set(keysByRow.values.flatMap { $0 })
        return manager.lights.filter { !claimed.contains($0.id) }
    }

    /// The latest advert-decoded state of the row's live light.
    func state(for rowID: String) -> BriturnState? {
        liveKey(for: rowID).flatMap { manager.state(for: $0) }
    }

    /// When the row's live light last told its state; nil when it is not live.
    func heardAt(for rowID: String) -> Date? {
        liveKey(for: rowID).flatMap { manager.lastState(for: $0) }
    }

    /// Sends one change over Bluetooth. False (nothing sent) when the row has
    /// no live peripheral: the caller then uses the cloud. `delivered` (main queue) says later
    /// whether the light acknowledged every write.
    func send(_ rowID: String, on: Bool? = nil, color: BriturnColour.RGB? = nil, brightness: Int? = nil,
              white: Bool = false, cct: Int? = nil, delivered: ((Bool) -> Void)? = nil) -> Bool {
        guard let key = liveKey(for: rowID) else { return false }
        return manager.sendBriturn(id: key, on: on, color: color, brightness: brightness, white: white, cct: cct,
                                   cctBrightness: BriturnControlRange.percent.upperBound, delivered: delivered)
    }
}

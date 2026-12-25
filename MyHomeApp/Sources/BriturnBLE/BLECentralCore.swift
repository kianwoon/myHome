// baseline-guard:allow new BLE source split out of BLEManager (perf: off the main thread)
// The CoreBluetooth side of BLEManager. Runs on ONE dedicated serial queue:
// the delegate callbacks (hundreds of duplicate adverts per second while
// scanning) never touch the main thread. Every mutable CB field below is
// confined to `queue`; the few facts the main actor must read synchronously
// (live ids, diagnostics, last-advert times) sit behind `lock`.
//
// The main actor sees state only through coalesced `BLEFlush` batches, sent
// at most once per `BLECentralCore.publishInterval` and only while adverts
// are heard. Raw rssi churn is never published (a light's rssi is frozen at
// first sight, as before).

import BriturnCloud
@preconcurrency import CoreBluetooth
import Foundation

/// One coalesced batch for the main actor. `lights`/`states`/`isBluetoothOn`
/// are nil when unchanged since the previous batch.
struct BLEFlush {
    var lights: [BLELight]?
    var states: [String: BriturnState]?
    var isBluetoothOn: Bool?
}

final class BLECentralCore: NSObject, @unchecked Sendable {
    /// Upper bound on main-actor publishes from BLE (2 Hz).
    static let publishInterval: TimeInterval = 0.5
    static let queueLabel = "myhome.ble.central"
    static let defaultIdleSeconds: TimeInterval = 2.5
    /// A write the light never acknowledged within this long counts as not delivered.
    static let defaultAckTimeoutSeconds: TimeInterval = 3
    /// A connect that has not reached notify-ready by then is abandoned and
    /// logged (e.g. the bulb's single link is held by the phone app).
    private static let connectTimeout: TimeInterval = 10
    private static let ffffServiceData = CBUUID(string: "0000FFFF-0000-1000-8000-00805F9B34FB")

    let queue = DispatchQueue(label: queueLabel, qos: .utility)
    /// Called on `queue` with each coalesced batch.
    var onFlush: ((BLEFlush) -> Void)?

    // MARK: queue-confined state
    private var central: CBCentralManager?
    private var peripherals: [String: CBPeripheral] = [:]   // id -> peripheral
    private var lights: [BLELight] = []
    private var states: [String: BriturnState] = [:]
    private var isBluetoothOn = false
    /// Whether the central should be scanning whenever Bluetooth is on. True
    /// from init for the desktop; set by start()/stopScanning() on iOS.
    private var scanWanted = false
    private let summaryInterval: TimeInterval
    /// Pre-filter advert accounting (every peripheral heard, accepted or not).
    private var advertUUIDsSeen: Set<UUID> = []
    private var advertUUIDsAccepted: Set<UUID> = []
    /// Last logged state-decode outcome per light (log the raw bytes again only on change).
    private var decodeLogged: [String: String] = [:]
    /// Last logged Tuya-style payload signature per peripheral (log again only on change).
    private var tuyaPayloadSeen: [UUID: String] = [:]
    // Identity is the PERIPHERAL UUID everywhere (ids, link state). Manufacturer
    // data is only ever used to decode state: the bytes once used as a "MAC"
    // were state plus a fixed product tail and collided across bulbs.
    /// Pending post-connect actions; the argument is nil on success or the
    /// failure reason (logged by the caller).
    private var connectRequests: [UUID: [(String?) -> Void]] = [:]
    private var writeChars: [UUID: CBCharacteristic] = [:]
    private var notifyReady: [UUID: Bool] = [:]
    private var seq: UInt8 = 0
    /// Devices commanded recently keep their connection briefly so a slider
    /// burst doesn't reconnect per step.
    private var disconnectTasks: [UUID: DispatchWorkItem] = [:]
    private var connectTimeouts: [UUID: DispatchWorkItem] = [:]
    private var lightsDirty = false
    private var statesDirty = false
    private var powerDirty = false
    private var flushScheduled = false
    /// Held add-device sessions: raw notify frames go to the observer (nil = the link dropped) and
    /// the idle disconnect leaves the link alone until `provisionClose`.
    private var provisionObservers: [UUID: (Data?) -> Void] = [:]
    /// How long a commanded link is held after the last command, and how long a write waits for its ack.
    private var idleSeconds = BLECentralCore.defaultIdleSeconds
    private var ackTimeoutSeconds = BLECentralCore.defaultAckTimeoutSeconds
    /// Acknowledged writes awaiting `didWriteValueFor`, oldest first per peripheral.
    private var pendingAcks: [UUID: [PendingAck]] = [:]

    /// One acknowledged write in flight. `completion` is cleared once reported (ack, timeout or
    /// disconnect); the entry stays queued until its own `didWrite` so later acks line up.
    private final class PendingAck {
        let op: String
        var completion: ((Bool) -> Void)?
        var timeout: DispatchWorkItem?
        init(op: String, completion: ((Bool) -> Void)?) {
            self.op = op
            self.completion = completion
        }
    }

    // MARK: lock-protected (read synchronously from the main actor)
    private let lock = NSLock()
    private var sharedAdverts: [String: BLEAdvertInfo] = [:]
    private var sharedLiveIDs: Set<String> = []
    private var sharedDiagnostics = BLEDiagnostics()
    private var sharedLastAdvert: [String: Date] = [:]
    private var sharedStateAt: [String: Date] = [:]
    private var sharedStates: [String: BriturnState] = [:]
    /// Signal strengths heard per light while a sampling window is open (nil = closed, nothing kept).
    private var sharedRSSISamples: [String: [Int]]?

    init(startCentral: Bool, summaryInterval: TimeInterval) {
        self.summaryInterval = summaryInterval
        super.init()
        sharedDiagnostics.authorization = BLEAuthorization(CBCentralManager.authorization)
        guard startCentral else { return }
        start()
    }

    /// Wants scanning on and creates the central if it does not exist yet
    /// (creating it is what raises the Bluetooth permission prompt on iOS).
    func start() {
        queue.async { [self] in
            scanWanted = true
            if let central {
                if central.state == .poweredOn { beginScan(central) }
            } else {
                central = CBCentralManager(delegate: self, queue: queue)
                scheduleSummary(every: summaryInterval)
            }
        }
    }

    /// Stops scanning (the central, links and live ids stay); start() resumes.
    func stopScanning() {
        queue.async { [self] in
            scanWanted = false
            guard let central else { return }
            central.stopScan()
            updateDiagnostics { $0.isScanning = false }
            // Scanning stops when the app leaves the front, where the idle-disconnect timer may
            // never fire (iOS suspends the app): drop idle links now so no light stays held.
            for peripheral in peripherals.values where peripheral.state != .disconnected {
                let key = peripheral.identifier
                guard connectRequests[key]?.isEmpty ?? true, provisionObservers[key] == nil else { continue }
                disconnectTasks[key]?.cancel()
                notifyReady[key] = false
                central.cancelPeripheralConnection(peripheral)
            }
        }
    }

    /// Duplicates ON: live state comes from repeated advertisements.
    private func beginScan(_ central: CBCentralManager) {
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        let scanning = central.isScanning
        updateDiagnostics { $0.isScanning = scanning }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The latest decoded state, stored together with its time (`lastState`), while the published
    /// states follow in batches.
    func latestState(for id: String) -> BriturnState? { locked { sharedStates[id] } }
    /// When `id` last told its state, the same one again included.
    func lastState(for id: String) -> Date? { locked { sharedStateAt[id] } }

    func hasPeripheral(id: String) -> Bool { locked { sharedLiveIDs.contains(id) } }
    /// The identity fields of the latest advert heard from `id` (nil when none parsed).
    func advertInfo(for id: String) -> BLEAdvertInfo? { locked { sharedAdverts[id] } }
    var diagnostics: BLEDiagnostics { locked { sharedDiagnostics } }    /// Time the latest accepted advert (or notify frame) for `id` was heard this run.
    func lastAdvert(for id: String) -> Date? { locked { sharedLastAdvert[id] } }

    /// Opens a sampling window: every advert heard from now keeps its signal strength, per light,
    /// until `endRSSISampling`. Read-only: it only listens to the scan already running.
    func beginRSSISampling() { locked { sharedRSSISamples = [:] } }

    /// Closes the window and returns what it heard (empty when none was open).
    func endRSSISampling() -> [String: [Int]] {
        locked {
            defer { sharedRSSISamples = nil }
            return sharedRSSISamples ?? [:]
        }
    }

    private func updateDiagnostics(_ change: (inout BLEDiagnostics) -> Void) {
        locked { change(&sharedDiagnostics) }
    }

    private func scheduleSummary(every interval: TimeInterval) {
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.logSummary()
            self?.scheduleSummary(every: interval)
        }
    }

    private func logSummary() {
        let d = diagnostics
        let total = advertUUIDsSeen.count, acc = advertUUIDsAccepted.count
        let lastSeen = d.lastDiscovery.map { ISO8601DateFormatter().string(from: $0) } ?? "never"
        BLELog.ble.notice("MyHome: BLE auth=\(d.authorization.rawValue, privacy: .public) state=\(d.state.rawValue, privacy: .public) scanning=\(d.isScanning ? 1 : 0, privacy: .public) live=\(d.liveCount, privacy: .public) lastSeen=\(lastSeen, privacy: .public) peripherals=\(total, privacy: .public) accepted=\(acc, privacy: .public) filtered=\(total - acc, privacy: .public)")
    }

    /// The one and only light identity: the CoreBluetooth peripheral UUID.
    static func lightID(for uuid: UUID) -> String { "ble-" + uuid.uuidString.lowercased() }

    // MARK: - Coalesced publishing

    /// Arms one flush per interval; adverts heard in between ride along.
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + Self.publishInterval) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.onFlush?(self.takeFlush())
        }
    }

    /// Builds the batch of changed fields and clears the dirty flags (queue only).
    func takeFlush() -> BLEFlush {
        let flush = BLEFlush(lights: lightsDirty ? lights : nil,
                             states: statesDirty ? states : nil,
                             isBluetoothOn: powerDirty ? isBluetoothOn : nil)
        lightsDirty = false
        statesDirty = false
        powerDirty = false
        return flush
    }

    // MARK: - Commands (enqueued from the main actor)

    /// LEDnetWF transport wrapper (version 0, single segment): every command
    /// to FF01 MUST be wrapped — raw bytes are ignored by this profile.
    /// [0x00 header][seq][0x80 0x00 frag][len BE][len+1][cmdId 10/11][payload]
    private func transport(_ command: [UInt8], expectsResponse: Bool = false) -> [UInt8] {
        seq = seq &+ 1
        let len = command.count
        return [0x00, seq, 0x80, 0x00,
                UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF),
                UInt8((len + 1) & 0xFF), expectsResponse ? 10 : 11] + command
    }

    /// `completion` (main queue) gets true once the light acknowledged the write (or the write
    /// went out unacknowledged), false when it was dropped, failed, timed out or the link fell.
    func send(id: String, op: String, command: [UInt8], completion: ((Bool) -> Void)? = nil) {
        queue.async { [self] in sendOnQueue(id: id, op: op, command: command, completion: completion) }
    }

    /// Changes the idle link hold and the ack timeout; nil keeps the current value.
    func configureLink(idleSeconds: TimeInterval?, ackTimeoutSeconds: TimeInterval?) {
        queue.async { [self] in
            if let idleSeconds { self.idleSeconds = idleSeconds }
            if let ackTimeoutSeconds { self.ackTimeoutSeconds = ackTimeoutSeconds }
        }
    }

    /// Reports a delivery outcome to `completion` on the main queue and logs it.
    private func deliver(_ completion: ((Bool) -> Void)?, id: String, op: String, ok: Bool, reason: String) {
        guard let completion else { return }
        if ok {
            BLELog.ble.notice("MyHome: BLE delivered id=\(id, privacy: .public) op=\(op, privacy: .public) ok reason=\(reason, privacy: .public)")
        } else {
            BLELog.ble.error("MyHome: BLE delivered id=\(id, privacy: .public) op=\(op, privacy: .public) failed reason=\(reason, privacy: .public)")
        }
        DispatchQueue.main.async { completion(ok) }
    }

    /// Reports a tracked write once; later reports for the same entry are ignored.
    private func finish(_ entry: PendingAck, id: String, ok: Bool, reason: String) {
        entry.timeout?.cancel()
        entry.timeout = nil
        guard let completion = entry.completion else { return }
        entry.completion = nil
        deliver(completion, id: id, op: entry.op, ok: ok, reason: reason)
    }

    /// Fails every write still waiting for an ack on this peripheral (the link is gone).
    private func failPendingAcks(_ key: UUID, reason: String) {
        let id = Self.lightID(for: key)
        for entry in pendingAcks[key] ?? [] { finish(entry, id: id, ok: false, reason: reason) }
        pendingAcks[key] = nil
    }

    private func label(_ peripheral: CBPeripheral) -> String {
        Self.lightID(for: peripheral.identifier)
    }

    private func sendOnQueue(id: String, op: String, command: [UInt8], completion: ((Bool) -> Void)?) {
        let wrapped = transport(command)
        BLELog.ble.notice("MyHome: BLE cmd id=\(id, privacy: .public) op=\(op, privacy: .public) bytes=\(wrapped.count, privacy: .public) head=\(BLEWire.hexPrefix(command), privacy: .public)")
        guard let peripheral = peripherals[id], let central else {
            BLELog.ble.error("MyHome: BLE drop id=\(id, privacy: .public) op=\(op, privacy: .public) reason=no-live-peripheral")
            deliver(completion, id: id, op: op, ok: false, reason: "no-live-peripheral")
            return
        }
        let key = peripheral.identifier
        if peripheral.state == .connected, notifyReady[key] == true, let writeChar = writeChars[key] {
            write(wrapped, op: op, to: peripheral, characteristic: writeChar, completion: completion)
            scheduleDisconnect(peripheral)
            return
        }
        connectAndThen(peripheral, central) { [weak self] failure in
            guard let self else { return }
            if let failure {
                BLELog.ble.error("MyHome: BLE drop id=\(id, privacy: .public) op=\(op, privacy: .public) reason=\(failure, privacy: .public)")
                self.deliver(completion, id: id, op: op, ok: false, reason: failure)
                return
            }
            guard peripheral.state == .connected, let writeChar = self.writeChars[key] else {
                BLELog.ble.error("MyHome: BLE drop id=\(id, privacy: .public) op=\(op, privacy: .public) reason=no-write-char-after-connect state=\(peripheral.state.rawValue, privacy: .public)")
                self.deliver(completion, id: id, op: op, ok: false, reason: "no-write-char-after-connect")
                return
            }
            self.write(wrapped, op: op, to: peripheral, characteristic: writeChar, completion: completion)
        }
    }

    /// Writes one frame. An acknowledged write joins the peripheral's ack queue (also without a
    /// `completion`, so every `didWriteValueFor` pairs with its own entry) and arms the ack timeout.
    private func write(_ bytes: [UInt8], op: String, to peripheral: CBPeripheral, characteristic: CBCharacteristic,
                       completion: ((Bool) -> Void)? = nil) {
        let props = BLEWire.describe(characteristic.properties)
        let id = label(peripheral)
        guard let type = BLEWire.writeType(for: characteristic.properties) else {
            BLELog.ble.error("MyHome: BLE drop id=\(id, privacy: .public) op=\(op, privacy: .public) reason=char-not-writable char=\(characteristic.uuid.uuidString, privacy: .public) props=\(props, privacy: .public)")
            deliver(completion, id: id, op: op, ok: false, reason: "char-not-writable")
            return
        }
        let typeName = type == .withResponse ? "withResponse" : "withoutResponse"
        BLELog.ble.notice("MyHome: BLE write id=\(id, privacy: .public) op=\(op, privacy: .public) char=\(characteristic.uuid.uuidString, privacy: .public) type=\(typeName, privacy: .public) len=\(bytes.count, privacy: .public) props=\(props, privacy: .public)")
        peripheral.writeValue(Data(bytes), for: characteristic, type: type)
        guard type == .withResponse else {
            deliver(completion, id: id, op: op, ok: true, reason: "written-without-response")
            return
        }
        let key = peripheral.identifier
        let entry = PendingAck(op: op, completion: completion)
        if completion != nil {
            let item = DispatchWorkItem { [weak self, weak entry] in
                guard let self, let entry else { return }
                self.finish(entry, id: id, ok: false, reason: "ack-timeout")
            }
            entry.timeout = item
            queue.asyncAfter(deadline: .now() + ackTimeoutSeconds, execute: item)
        }
        pendingAcks[key, default: []].append(entry)
    }

    private func scheduleDisconnect(_ peripheral: CBPeripheral) {
        let key = peripheral.identifier
        disconnectTasks[key]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.connectRequests[key]?.isEmpty ?? true, self.provisionObservers[key] == nil else { return }
            BLELog.ble.notice("MyHome: BLE idle disconnect id=\(self.label(peripheral), privacy: .public)")
            self.notifyReady[key] = false
            self.central?.cancelPeripheralConnection(peripheral)
        }
        disconnectTasks[key] = item
        queue.asyncAfter(deadline: .now() + idleSeconds, execute: item)
    }

    private func connectAndThen(_ peripheral: CBPeripheral, _ central: CBCentralManager,
                                _ after: @escaping (String?) -> Void) {
        let key = peripheral.identifier
        disconnectTasks[key]?.cancel()
        connectRequests[key, default: []].append(after)
        let pending = connectRequests[key]?.count ?? 0
        let id = label(peripheral)
        switch peripheral.state {
        case .connected where notifyReady[key] == true:
            finishConnect(peripheral, failure: nil)
        case .connected:
            // Connected but discovery never finished (or failed): redo it
            // rather than waiting for a notify-ready that will never come.
            BLELog.ble.notice("MyHome: BLE connected-not-ready id=\(id, privacy: .public) pending=\(pending, privacy: .public) -> rediscover")
            peripheral.delegate = self
            peripheral.discoverServices([BLEWire.service])
            armConnectTimeout(peripheral)
        case .connecting:
            BLELog.ble.notice("MyHome: BLE connect in progress id=\(id, privacy: .public) pending=\(pending, privacy: .public)")
        default:
            BLELog.ble.notice("MyHome: BLE connect requested id=\(id, privacy: .public) state=\(peripheral.state.rawValue, privacy: .public) pending=\(pending, privacy: .public)")
            central.connect(peripheral)
            armConnectTimeout(peripheral)
        }
    }

    private func armConnectTimeout(_ peripheral: CBPeripheral) {
        let key = peripheral.identifier
        connectTimeouts[key]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.notifyReady[key] != true else { return }
            BLELog.ble.error("MyHome: BLE connect timeout id=\(self.label(peripheral), privacy: .public) state=\(peripheral.state.rawValue, privacy: .public) (link held by another central, e.g. the phone app?)")
            self.central?.cancelPeripheralConnection(peripheral)
            self.finishConnect(peripheral, failure: "connect-timeout")
        }
        connectTimeouts[key] = item
        queue.asyncAfter(deadline: .now() + Self.connectTimeout, execute: item)
    }

    /// Drain every queued action for this peripheral exactly once.
    private func finishConnect(_ peripheral: CBPeripheral, failure: String?) {
        let key = peripheral.identifier
        connectTimeouts[key]?.cancel()
        connectTimeouts[key] = nil
        let callbacks = connectRequests[key] ?? []
        connectRequests[key] = nil
        callbacks.forEach { $0(failure) }
        // Re-arm the idle disconnect: the connect path cancelled it, and
        // without this the link stayed up forever (blocking the phone app).
        if failure == nil { scheduleDisconnect(peripheral) }
    }

    private func resetLink(_ peripheral: CBPeripheral) {
        let key = peripheral.identifier
        notifyReady[key] = false
        writeChars[key] = nil
        disconnectTasks[key]?.cancel()
        disconnectTasks[key] = nil
        failPendingAcks(key, reason: "link-reset")
    }

    // MARK: - Held add-device session (raw frames; see BLEProvisionLink)

    /// Connects to `id` and holds the link until `provisionClose`; notify frames go to `observer`.
    /// `completion` gets nil on success or the failure reason.
    func provisionOpen(id: String, observer: @escaping (Data?) -> Void, completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            guard let peripheral = peripherals[id], let central else {
                completion("no-live-peripheral")
                return
            }
            provisionObservers[peripheral.identifier] = observer
            connectAndThen(peripheral, central) { failure in
                if failure != nil { self.provisionObservers[peripheral.identifier] = nil }
                completion(failure)
            }
        }
    }

    /// Wraps `payload` as `command` in the given header version, splits it to the link's write size
    /// and writes the frames in order (acknowledged writes). `completion` gets nil or a reason.
    func provisionSend(id: String, command: UInt8, payload: [UInt8], version: UInt8,
                       completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            guard let peripheral = peripherals[id], peripheral.state == .connected,
                  let writeChar = writeChars[peripheral.identifier] else {
                completion("not-connected")
                return
            }
            seq = seq &+ 1
            // iOS reports a large acknowledged-write size whatever the MTU (a frame over the MTU would
            // go as an ATT long write, which the Android app never uses): size from the unacknowledged
            // length (the MTU payload) and the doc's per-header cap, and log both.
            let acknowledged = peripheral.maximumWriteValueLength(for: .withResponse)
            let mtuPayload = peripheral.maximumWriteValueLength(for: .withoutResponse)
            let maxWrite = min(mtuPayload, version == 1 ? BriturnFrame.maxPacketV1 : BriturnFrame.maxPacketV0)
            let frames = BriturnFrame.encode(command: command, payload: payload, seq: seq, version: version, maxPacket: maxWrite)
            BLELog.ble.notice("MyHome: BLE add cmd=\(command, privacy: .public) payloadBytes=\(payload.count, privacy: .public) hdr=\(version, privacy: .public) frames=\(frames.count, privacy: .public) maxWrite=\(maxWrite, privacy: .public) mtuPayload=\(mtuPayload, privacy: .public) ackedMax=\(acknowledged, privacy: .public)")
            for frame in frames { write(frame, op: "add-\(command)", to: peripheral, characteristic: writeChar) }
            completion(nil)
        }
    }

    /// Releases the hold and drops the link.
    func provisionClose(id: String) {
        queue.async { [self] in
            guard let peripheral = peripherals[id] else { return }
            provisionObservers[peripheral.identifier] = nil
            notifyReady[peripheral.identifier] = false
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    // MARK: - Advert decoding

    /// Records a decoded state; marks the batch dirty only on a real change.
    private func setState(_ id: String, _ state: BriturnState) {
        let now = Date()
        locked {
            sharedStates[id] = state
            sharedStateAt[id] = now
        }
        guard states[id] != state else { return }
        states[id] = state
        statesDirty = true
    }

    /// ZengGe power byte: 0x23 on, 0x24 off; nil for any other value.
    static func decodePower(_ byte: UInt8) -> Bool? {
        switch byte {
        case 0x23: return true
        case 0x24: return false
        default: return nil
        }
    }

    /// Decode the ZengGe v7 manufacturer block. Verified live: with company
    /// id included (CoreBluetooth), POWER sits at byte 3 (0x23 on / 0x24 off).
    /// Only power is trusted here — colour offsets vary by firmware and painted
    /// garbage once already. r/g/b are decoded only when sub_mode is 0xF0
    /// (RGB active); otherwise the state is treated as non-colour.
    private func decodeState(_ id: String, mfr: Data, hasServiceData: Bool) {
        let b = [UInt8](mfr)
        guard b.count >= 12 else { logDecode(id, b, hasServiceData: hasServiceData, outcome: "short"); return }
        let stateOffset = (hasServiceData && b[1] >= 7) ? 3 : 14
        guard b.count >= stateOffset + 11 else {
            logDecode(id, b, hasServiceData: hasServiceData, outcome: "short@\(stateOffset)")
            return
        }
        let s = Array(b[stateOffset...])
        // Power is tri-state on the wire: 0x23 on, 0x24 off, anything else is
        // an unrecognised layout — leave the light unknown, never "off".
        guard let on = Self.decodePower(s[0]) else {
            if decodeCompact(id, b, hasServiceData: hasServiceData) { return }
            logDecode(id, b, hasServiceData: hasServiceData, outcome: String(format: "unknown@%d=%02x", stateOffset, s[0]))
            return
        }
        logDecode(id, b, hasServiceData: hasServiceData, outcome: "\(on ? "on" : "off")@\(stateOffset)")
        let subMode = s[2]
        let r = Int(s[4]), g = Int(s[5]), bl = Int(s[6])
        let isWhite = subMode == 0x0F
        let rgbActive = subMode == 0xF0 || (!isWhite && !(r == 0 && g == 0 && bl == 0))
        setState(id, BriturnState(
            on: on,
            rawPower: Int(s[0]),
            mode: Int(s[1]),
            r: (rgbActive && !isWhite) ? r : 0,
            g: (rgbActive && !isWhite) ? g : 0,
            b: (rgbActive && !isWhite) ? bl : 0,
            w: rgbActive ? 0 : Int(s[3])
        ))
    }

    /// Where the power byte sits in the compact advert (company id already stripped):
    /// `4c 23 61 01 50 0f …`, 27 bytes, the rest of the frame zero.
    static let compactPowerIndex = 1

    /// The compact advert every light sent on iPhone (live 2026-12-15, 26 lights): power at
    /// `compactPowerIndex`, and the state-frame offsets above all zero. Its byte matched the
    /// cloud's on/off for all 23 lights the cloud had a reading for. Only power is read; the
    /// colour fields keep the light's last decoded values. False: not this layout.
    private func decodeCompact(_ id: String, _ b: [UInt8], hasServiceData: Bool) -> Bool {
        guard b.count > Self.compactPowerIndex, let on = Self.decodePower(b[Self.compactPowerIndex]) else { return false }
        logDecode(id, b, hasServiceData: hasServiceData, outcome: "\(on ? "on" : "off")@\(Self.compactPowerIndex)")
        let last = states[id]
        setState(id, BriturnState(on: on, rawPower: Int(b[Self.compactPowerIndex]), mode: last?.mode ?? 0,
                                  r: last?.r ?? 0, g: last?.g ?? 0, b: last?.b ?? 0, w: last?.w ?? 0))
        return true
    }

    /// Diagnostic: the raw manufacturer bytes behind each light's decode outcome, logged when
    /// the outcome changes (adverts carry the light's state and MAC, never a key).
    private func logDecode(_ id: String, _ bytes: [UInt8], hasServiceData: Bool, outcome: String) {
        guard decodeLogged[id] != outcome else { return }
        decodeLogged[id] = outcome
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        BLELog.ble.notice("MyHome: BLE state decode id=\(id, privacy: .public) outcome=\(outcome, privacy: .public) svcdata=\(hasServiceData, privacy: .public) len=\(bytes.count, privacy: .public) mfr=\(hex, privacy: .public)")
    }

    /// Registers a discovered light under its peripheral-UUID id and decodes
    /// state. Returns the id and whether it is new this run (queue only).
    func noteLight(uuid: UUID, name: String, rssi: Int, mfr: Data, hasServiceData: Bool) -> (id: String, isNew: Bool) {
        let id = Self.lightID(for: uuid)
        let isNew = !lights.contains { $0.id == id }
        if isNew {
            lights.append(BLELight(id: id, name: name, rssi: rssi))
            lights.sort { $0.name < $1.name }
            lightsDirty = true
        }
        if !mfr.isEmpty {
            decodeState(id, mfr: mfr, hasServiceData: hasServiceData)
        }
        return (id, isNew)
    }

    /// The accepted-advert path shared by the delegate and tests (queue only):
    /// registers the light, records liveness, and arms the coalesced flush.
    func ingestAccepted(uuid: UUID, peripheral: CBPeripheral?, name: String, rssi: Int,
                        mfr: Data, hasServiceData: Bool) {
        let (id, isNew) = noteLight(uuid: uuid, name: name, rssi: rssi,
                                    mfr: mfr, hasServiceData: hasServiceData)
        if let peripheral { peripherals[id] = peripheral }
        if isNew { BLELog.ble.notice("MyHome: BLE live peripheral id=\(id, privacy: .public) name=\(name, privacy: .public)") }
        let now = Date()
        let liveCount = peripherals.count
        locked {
            sharedLiveIDs.insert(id)
            sharedLastAdvert[id] = now
            sharedRSSISamples?[id, default: []].append(rssi)
            sharedDiagnostics.liveCount = liveCount
            sharedDiagnostics.lastDiscovery = now
        }
        // Every heard advert arms (at most) one flush per interval: the batch
        // carries only changed fields, and the store uses it as its tick.
        scheduleFlush()
    }

    private func isZenggeMfrKey(_ key: Int) -> Bool {
        (0x5A00...0x5AFF).contains(key)
    }

    /// Feasibility log for Tuya-style adverts (public broadcast data): once per
    /// peripheral per run, again if the service/manufacturer bytes change.
    private func logTuyaAdvert(peripheral: CBPeripheral, name: String, advertisementData: [String: Any], rssi: Int) {
        let svcs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let mfrData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        var company: Int?
        if let d = mfrData, d.count >= 2 { company = Int(d[d.startIndex]) | (Int(d[d.startIndex + 1]) << 8) }
        guard BLEAdvert.isTuyaAdvert(name: name, mfrCompanyID: company, serviceUUIDs: svcs) else { return }
        let sd = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]) ?? [:]
        let svcList = svcs.map(\.uuidString).joined(separator: ",")
        let sdList = sd.sorted { $0.key.uuidString < $1.key.uuidString }
            .map { "\($0.key.uuidString):\(BLEAdvert.hexString($0.value))" }.joined(separator: ",")
        let mfrHex = mfrData.map(BLEAdvert.hexString) ?? ""
        let signature = "\(svcList)|\(sdList)|\(mfrHex)"
        guard tuyaPayloadSeen[peripheral.identifier] != signature else { return }
        tuyaPayloadSeen[peripheral.identifier] = signature
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        BLELog.ble.notice("MyHome: BLE tuya uuid=\(peripheral.identifier.uuidString.lowercased(), privacy: .public) name=\(name, privacy: .public) rssi=\(rssi, privacy: .public) svc=[\(svcList, privacy: .public)] svcdata=[\(sdList, privacy: .public)] mfr=\(mfrHex, privacy: .public) connectable=\(connectable, privacy: .public)")
    }
}

extension BLECentralCore: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let on = central.state == .poweredOn
        if on != isBluetoothOn {
            isBluetoothOn = on
            powerDirty = true
        }
        if on && scanWanted { beginScan(central) }
        let scanning = on && central.isScanning
        updateDiagnostics { d in
            d.authorization = BLEAuthorization(CBCentralManager.authorization)
            d.state = BLEPowerState(central.state)
            d.isScanning = scanning
        }
        logSummary()
        scheduleFlush()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = localName ?? peripheral.name ?? ""
        let accepted = name.hasPrefix("IOTWF") || name.hasPrefix("LEDnetWF") || name.hasPrefix("IOTBT")
        // Pre-filter log: every peripheral once per run, whatever its name.
        if advertUUIDsSeen.insert(peripheral.identifier).inserted {
            BLELog.ble.notice("MyHome: BLE adv uuid=\(peripheral.identifier.uuidString.lowercased(), privacy: .public) name=\(localName ?? "", privacy: .public) periphName=\(peripheral.name ?? "", privacy: .public) rssi=\(RSSI.intValue, privacy: .public) mfr=\(BLEAdvert.mfrSummary(advertisementData), privacy: .public) accepted=\(accepted, privacy: .public)")
        }
        logTuyaAdvert(peripheral: peripheral, name: name, advertisementData: advertisementData, rssi: RSSI.intValue)
        guard accepted else { return }
        advertUUIDsAccepted.insert(peripheral.identifier)

        var mfr = Data()
        var hasServiceData = false
        if let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
           let sd = serviceData[Self.ffffServiceData], sd.count >= 16 {
            hasServiceData = true
        }
        if let all = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, all.count >= 2 {
            // raw AD blob includes the company id at the start
            mfr = all.count >= 29 ? all.subdata(in: 2..<all.count) : all
        }
        for (key, value) in (advertisementData[CBAdvertisementDataManufacturerDataKey] as? [AnyHashable: Data]) ?? [:] {
            if let keyNumber = key as? Int, isZenggeMfrKey(keyNumber) { mfr = value }
        }

        ingestAccepted(uuid: peripheral.identifier, peripheral: peripheral, name: name,
                       rssi: RSSI.intValue, mfr: mfr, hasServiceData: hasServiceData)
        if let all = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           let info = BLEAdvertInfo.parse(all) {
            let id = Self.lightID(for: peripheral.identifier)
            locked { sharedAdverts[id] = info }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        BLELog.ble.error("MyHome: BLE didFailToConnect id=\(self.label(peripheral), privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        resetLink(peripheral)
        finishConnect(peripheral, failure: "connect-failed")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let pending = connectRequests[peripheral.identifier]?.count ?? 0
        BLELog.ble.notice("MyHome: BLE didDisconnect id=\(self.label(peripheral), privacy: .public) pending=\(pending, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        resetLink(peripheral)
        provisionObservers[peripheral.identifier]?(nil)
        if pending > 0 { finishConnect(peripheral, failure: "disconnected-before-ready") }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        BLELog.ble.notice("MyHome: BLE didConnect id=\(self.label(peripheral), privacy: .public)")
        peripheral.delegate = self
        peripheral.discoverServices([BLEWire.service])
    }
}

extension BLECentralCore: CBPeripheralDelegate {
    private func failDiscovery(_ peripheral: CBPeripheral, reason: String) {
        BLELog.ble.error("MyHome: BLE discovery failed id=\(self.label(peripheral), privacy: .public) reason=\(reason, privacy: .public)")
        central?.cancelPeripheralConnection(peripheral)
        resetLink(peripheral)
        finishConnect(peripheral, failure: reason)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let uuids = services.map { $0.uuid.uuidString }.joined(separator: ",")
        BLELog.ble.notice("MyHome: BLE services id=\(self.label(peripheral), privacy: .public) uuids=[\(uuids, privacy: .public)] error=\(error?.localizedDescription ?? "none", privacy: .public)")
        if let error {
            failDiscovery(peripheral, reason: "services-error " + error.localizedDescription)
            return
        }
        guard !services.isEmpty else {
            failDiscovery(peripheral, reason: "no-FFFF-service")
            return
        }
        for service in services {
            peripheral.discoverCharacteristics([BLEWire.writeChar, BLEWire.notifyChar], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let key = peripheral.identifier
        let chars = service.characteristics ?? []
        let summary = chars.map { "\($0.uuid.uuidString)(\(BLEWire.describe($0.properties)))" }.joined(separator: ",")
        BLELog.ble.notice("MyHome: BLE characteristics id=\(self.label(peripheral), privacy: .public) service=\(service.uuid.uuidString, privacy: .public) chars=[\(summary, privacy: .public)] error=\(error?.localizedDescription ?? "none", privacy: .public)")
        if let error {
            failDiscovery(peripheral, reason: "characteristics-error " + error.localizedDescription)
            return
        }
        var notifyChar: CBCharacteristic?
        for characteristic in chars {
            if characteristic.uuid == BLEWire.writeChar { writeChars[key] = characteristic }
            if characteristic.uuid == BLEWire.notifyChar { notifyChar = characteristic }
        }
        guard writeChars[key] != nil else {
            failDiscovery(peripheral, reason: "no-FF01-write-char")
            return
        }
        if let notifyChar {
            peripheral.setNotifyValue(true, for: notifyChar)
        } else {
            // No FF02: nothing would ever report notify-ready, so the queue
            // used to strand. Writes do not need notifications.
            BLELog.ble.notice("MyHome: BLE no FF02 notify char id=\(self.label(peripheral), privacy: .public) -> ready without notify")
            notifyReady[key] = true
            finishConnect(peripheral, failure: nil)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == BLEWire.notifyChar else { return }
        let key = peripheral.identifier
        BLELog.ble.notice("MyHome: BLE notify id=\(self.label(peripheral), privacy: .public) enabled=\(characteristic.isNotifying ? 1 : 0, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        // A notify failure used to strand every queued command; the write
        // characteristic is usable regardless, so proceed when we have it.
        guard writeChars[key] != nil else {
            failDiscovery(peripheral, reason: "notify-without-write-char")
            return
        }
        notifyReady[key] = true
        finishConnect(peripheral, failure: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = peripheral.identifier
        if let entry = pendingAcks[key]?.first {
            pendingAcks[key]?.removeFirst()
            finish(entry, id: label(peripheral), ok: error == nil, reason: error?.localizedDescription ?? "acked")
        }
        if let error {
            BLELog.ble.error("MyHome: BLE didWrite id=\(self.label(peripheral), privacy: .public) char=\(characteristic.uuid.uuidString, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        } else {
            BLELog.ble.notice("MyHome: BLE didWrite id=\(self.label(peripheral), privacy: .public) char=\(characteristic.uuid.uuidString, privacy: .public) ok")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let observer = provisionObservers[peripheral.identifier], characteristic.uuid == BLEWire.notifyChar {
            if let data = characteristic.value { observer(data) }
            return
        }
        guard let data = characteristic.value, data.count >= 8 else { return }
        // Re-based array: the old ArraySlice kept indices from 8, so the
        // relative subscripts below trapped. Offsets are relative to byte 8.
        let payload = Array([UInt8](data)[8...])
        // JSON-wrapped or binary payloads; either way the hex state frame
        // starts with 81 — decode power/mode/rgb the same as the WiFi path.
        guard payload.first == 0x81, payload.count >= 14 else { return }
        // Keyed by peripheral.identifier, like every other GATT callback.
        let id = label(peripheral)
        guard peripherals[id] != nil else { return }
        let now = Date()
        locked { sharedLastAdvert[id] = now }
        guard let on = Self.decodePower(payload[2]) else { return }
        setState(id, BriturnState(
            on: on,
            rawPower: Int(payload[2]),
            mode: Int(payload[3]),
            r: Int(payload[6]),
            g: Int(payload[7]),
            b: Int(payload[8]),
            w: Int(payload[5])
        ))
        scheduleFlush()
    }
}

/// Pure advert helpers (nonisolated; used on the BLE queue and in tests).
enum BLEAdvert {
    /// Tuya BLE identifiers (feasibility logging only; no behaviour depends on them).
    static let tuyaNamePrefixes = ["TY", "TUYA_"]
    static let tuyaMfrCompanyID = 0x07D0
    static let tuyaServiceUUIDs: Set<CBUUID> = [CBUUID(string: "1910"), CBUUID(string: "A201"), CBUUID(string: "FD50")]

    /// True when an advert looks like a Tuya BLE device (name, company id or service UUID).
    static func isTuyaAdvert(name: String, mfrCompanyID: Int?, serviceUUIDs: [CBUUID]) -> Bool {
        if tuyaNamePrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        if let id = mfrCompanyID, id == tuyaMfrCompanyID { return true }
        return serviceUUIDs.contains { tuyaServiceUUIDs.contains($0) }
    }

    static func hexString(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// "<companyId hex>/<payload length>" of the advertised manufacturer data, or "none".
    static func mfrSummary(_ adv: [String: Any]) -> String {
        let raw = adv[CBAdvertisementDataManufacturerDataKey]
        if let all = raw as? Data, all.count >= 2 {
            let company = Int(all[all.startIndex]) | (Int(all[all.startIndex + 1]) << 8)
            return String(format: "%04x/%d", company, all.count - 2)
        }
        if let dict = raw as? [AnyHashable: Data], let (k, v) = dict.first, let company = k as? Int {
            return String(format: "%04x/%d", company, v.count)
        }
        return "none"
    }
}

import Foundation

#if canImport(CoreBluetooth)
import CoreBluetooth

// CoreBluetooth transport. Owns its own CBCentralManager (separate from BriturnBLE's),
// created lazily on its own serial queue the first time it is used. Every piece of
// mutable state below is touched on `queue` only. Under XCTest no central is ever
// created (the host has no Bluetooth usage description; TCC would abort the process),
// mirroring the guard in BriturnBLE's BLEManager.

public final class TuyaBLECentralTransport: NSObject, TuyaBLETransport, @unchecked Sendable {
    nonisolated public static let isUnderXCTest = NSClassFromString("XCTestCase") != nil

    private let queue = DispatchQueue(label: "tuyable.central")
    private var central: CBCentralManager?
    private var sinks: [UUID: AsyncStream<TuyaBLEAdvertReport>.Continuation] = [:]
    private var merged: [UUID: TuyaBLEAdvertisement] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var registry = TuyaBLEConnectionRegistry<ConnectAttempt, Link>()
    private var scanning = false
    /// How long `Link.disconnect()` waits for the radio's disconnect callback before it
    /// drops the link itself.
    private let disconnectTimeout: TimeInterval
    /// Report every advert callback instead of the first per peripheral. A liveness check
    /// ("heard within N seconds") needs this: without it each device is reported once per scan.
    private let allowDuplicateAdverts: Bool

    public init(disconnectTimeout: TimeInterval, allowDuplicateAdverts: Bool = false) {
        self.disconnectTimeout = disconnectTimeout
        self.allowDuplicateAdverts = allowDuplicateAdverts
        super.init()
    }

    private func ensureCentral() -> CBCentralManager? {
        if central == nil, !Self.isUnderXCTest {
            central = CBCentralManager(delegate: self, queue: queue)
        }
        return central
    }

    // MARK: - Adverts

    public func adverts() -> AsyncStream<TuyaBLEAdvertReport> {
        AsyncStream { continuation in
            let token = UUID()
            queue.async { [self] in
                guard ensureCentral() != nil else { continuation.finish(); return }
                sinks[token] = continuation
                startScanIfPossible()
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    self.sinks[token] = nil
                    if self.sinks.isEmpty { self.stopScan() }
                }
            }
        }
    }

    private func startScanIfPossible() {
        guard let central, central.state == .poweredOn, !sinks.isEmpty, !scanning else { return }
        scanning = true
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicateAdverts])
    }

    private func stopScan() {
        guard scanning, let central else { return }
        scanning = false
        if central.state == .poweredOn { central.stopScan() }
    }

    private static func isCandidate(_ advert: TuyaBLEAdvertisement) -> Bool {
        if advert.serviceData[TuyaBLEWire.advertServiceUUID] != nil
            || advert.serviceData[TuyaBLEWire.advertServiceUUIDNew] != nil { return true }
        if advert.serviceUUIDs.contains(TuyaBLEWire.advertServiceUUID)
            || advert.serviceUUIDs.contains(TuyaBLEWire.advertServiceUUIDNew) { return true }
        if let mfr = advert.manufacturerData, mfr.count >= 2 {
            return UInt16(mfr[0]) | UInt16(mfr[1]) << 8 == TuyaBLEWire.manufacturerCompanyID
        }
        return false
    }

    // MARK: - Connecting

    public func connect(_ peripheralID: String, timeout: TimeInterval) async throws -> TuyaBLELink {
        guard let identifier = UUID(uuidString: peripheralID) else { throw TuyaBLEError.connectFailed("peripheral id") }
        let attempt = ConnectAttempt()
        queue.async { [self] in
            guard let central = ensureCentral() else { attempt.outcome.fulfil(.failure(TuyaBLEError.bluetoothUnavailable)); return }
            // One attempt or link per peripheral: the caller serializes per device.
            do { try registry.register(attempt, for: identifier) } catch { attempt.outcome.fulfil(.failure(error)); return }
            switch central.state {
            case .poweredOn: begin(identifier, attempt)
            case .unknown, .resetting: break // didUpdateState continues it
            default: fail(identifier, TuyaBLEError.bluetoothUnavailable)
            }
        }
        do {
            return try await attempt.outcome.value(timeout: timeout, stage: "connection")
        } catch {
            queue.async { [self] in
                // Only the attempt that is still registered may cancel the shared peripheral.
                if registry.release(attempt, for: identifier), let peripheral = attempt.peripheral {
                    central?.cancelPeripheralConnection(peripheral)
                }
            }
            throw error
        }
    }

    private func begin(_ identifier: UUID, _ attempt: ConnectAttempt) {
        guard let central else { return }
        let peripheral = peripherals[identifier] ?? central.retrievePeripherals(withIdentifiers: [identifier]).first
        guard let peripheral else { fail(identifier, TuyaBLEError.deviceNotFound); return }
        peripherals[identifier] = peripheral
        attempt.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    private func fail(_ identifier: UUID, _ error: Error) {
        let attempt = registry.removeAttempt(for: identifier)
        attempt?.outcome.fulfil(.failure(error))
    }

    final class ConnectAttempt: @unchecked Sendable {
        let outcome = TuyaBLEOneShot<TuyaBLELink>()
        var peripheral: CBPeripheral?
        var notifyCharacteristic: CBCharacteristic?
        var writeCharacteristic: CBCharacteristic?
    }

    /// One live GATT link. Mutable state is touched on the transport's queue only.
    final class Link: TuyaBLELink, @unchecked Sendable {
        let peripheral: CBPeripheral
        let characteristic: CBCharacteristic
        let queue: DispatchQueue
        let notifications: AsyncStream<[UInt8]>
        let sink: AsyncStream<[UInt8]>.Continuation
        var connected = true
        var pendingWrite: CheckedContinuation<Void, Error>?
        /// Called with true when the radio is ready, false when the link closed.
        var readyWaiters: [(Bool) -> Void] = []
        var closeWaiters: [CheckedContinuation<Void, Never>] = []
        weak var owner: TuyaBLECentralTransport?

        init(peripheral: CBPeripheral, characteristic: CBCharacteristic, queue: DispatchQueue, owner: TuyaBLECentralTransport) {
            self.peripheral = peripheral
            self.characteristic = characteristic
            self.queue = queue
            self.owner = owner
            var captured: AsyncStream<[UInt8]>.Continuation!
            notifications = AsyncStream { captured = $0 }
            sink = captured
        }

        /// Like the proven probe: acknowledged writes when the characteristic offers them.
        func write(_ fragment: [UInt8]) async throws {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                queue.async { [self] in
                    guard connected else { done.resume(throwing: TuyaBLEError.disconnected); return }
                    let data = Data(fragment)
                    if characteristic.properties.contains(.write) {
                        pendingWrite = done
                        peripheral.writeValue(data, for: characteristic, type: .withResponse)
                    } else if peripheral.canSendWriteWithoutResponse {
                        peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
                        done.resume()
                    } else {
                        readyWaiters.append { [self] open in
                            guard open else { done.resume(throwing: TuyaBLEError.disconnected); return }
                            peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
                            done.resume()
                        }
                    }
                }
            }
        }

        /// Returns once the link is closed and gone from the registry (`closed()` runs after the
        /// registry entry is removed), so an immediate reconnect to the same device is not `busy`.
        /// When the radio never reports the disconnect, the transport drops the link itself after
        /// `disconnectTimeout`, so this never hangs.
        func disconnect() async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                queue.async { [self] in
                    guard connected, let owner else { done.resume(); return }
                    closeWaiters.append(done)
                    owner.cancel(peripheral)
                    owner.forceClose(self)
                }
            }
        }

        func closed() {
            connected = false
            let closing = closeWaiters
            closeWaiters = []
            defer { for waiter in closing { waiter.resume() } }
            sink.finish()
            pendingWrite?.resume(throwing: TuyaBLEError.disconnected)
            pendingWrite = nil
            let waiting = readyWaiters
            readyWaiters = []
            for waiter in waiting { waiter(false) }
        }
    }

    fileprivate func cancel(_ peripheral: CBPeripheral) {
        central?.cancelPeripheralConnection(peripheral)
    }

    /// Closes `link` after `disconnectTimeout` if the radio has not already: the registry
    /// entry goes first (so the next connect is not `busy`), then `closed()` wakes the waiters.
    /// A non-finite or oversized timeout closes at once rather than never.
    fileprivate func forceClose(_ link: Link) {
        let delay = (try? TuyaBLETimeout.nanoseconds(disconnectTimeout)) ?? 0
        queue.asyncAfter(deadline: .now() + .nanoseconds(Int(min(delay, UInt64(Int.max))))) { [weak self, weak link] in
            guard let self, let link, link.connected else { return }
            if self.registry.links[link.peripheral.identifier] === link {
                _ = self.registry.removeLink(for: link.peripheral.identifier)
            }
            link.closed()
        }
    }
}

// MARK: - Delegates (all callbacks arrive on `queue`)

extension TuyaBLECentralTransport: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            startScanIfPossible()
            for (identifier, attempt) in registry.attempts where attempt.peripheral == nil { begin(identifier, attempt) }
        default:
            // Any state but poweredOn (unknown, resetting, poweredOff, unauthorized, unsupported):
            // no GATT connection can be live and the cached CBPeripheral objects are stale. Close
            // the links (pending writes fail, notification streams finish).
            scanning = false
            for link in registry.removeAllLinks() { link.closed() }
            peripherals = [:]
            merged = [:]
            // Attempts that have not started wait out unknown/resetting (begin() runs on poweredOn);
            // the rest fail.
            let waitsForRadio = central.state == .unknown || central.state == .resetting
            for (identifier, attempt) in registry.attempts where !(waitsForRadio && attempt.peripheral == nil) {
                fail(identifier, TuyaBLEError.bluetoothUnavailable)
            }
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let identifier = peripheral.identifier
        peripherals[identifier] = peripheral
        var advert = merged[identifier] ?? TuyaBLEAdvertisement()
        if let data = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (uuid, bytes) in data { advert.serviceData[uuid.uuidString.uppercased()] = [UInt8](bytes) }
        }
        if let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            for uuid in uuids where !advert.serviceUUIDs.contains(uuid.uuidString.uppercased()) {
                advert.serviceUUIDs.append(uuid.uuidString.uppercased())
            }
        }
        if let mfr = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data { advert.manufacturerData = [UInt8](mfr) }
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String { advert.localName = name }
        merged[identifier] = advert
        guard Self.isCandidate(advert) else { return }
        let report = TuyaBLEAdvertReport(peripheralID: identifier.uuidString, rssi: RSSI.intValue, advertisement: advert)
        for sink in sinks.values { sink.yield(report) }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: TuyaBLEWire.gattService)])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail(peripheral.identifier, TuyaBLEError.connectFailed("link"))
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        registry.removeLink(for: peripheral.identifier)?.closed()
        fail(peripheral.identifier, TuyaBLEError.disconnected)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let id = peripheral.identifier
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: TuyaBLEWire.gattService) }) else {
            fail(id, TuyaBLEError.connectFailed("service")); cancel(peripheral); return
        }
        peripheral.discoverCharacteristics([CBUUID(string: TuyaBLEWire.notifyCharacteristic),
                                            CBUUID(string: TuyaBLEWire.writeCharacteristic)], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier
        guard let attempt = registry.attempts[id] else { return }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == CBUUID(string: TuyaBLEWire.notifyCharacteristic) { attempt.notifyCharacteristic = characteristic }
            if characteristic.uuid == CBUUID(string: TuyaBLEWire.writeCharacteristic) { attempt.writeCharacteristic = characteristic }
        }
        guard error == nil, let notify = attempt.notifyCharacteristic, let write = attempt.writeCharacteristic else {
            fail(id, TuyaBLEError.connectFailed("characteristics")); cancel(peripheral); return
        }
        // Never orphan a previous link: its writers and notification stream would hang.
        registry.install(Link(peripheral: peripheral, characteristic: write, queue: queue, owner: self), for: id)?.closed()
        peripheral.setNotifyValue(true, for: notify)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let id = peripheral.identifier
        guard characteristic.uuid == CBUUID(string: TuyaBLEWire.notifyCharacteristic), let attempt = registry.attempts[id] else { return }
        guard error == nil, characteristic.isNotifying, let link = registry.links[id] else {
            fail(id, TuyaBLEError.connectFailed("notifications")); cancel(peripheral); return
        }
        _ = registry.removeAttempt(for: id)
        // The caller may have timed out already; then nobody owns this link, so drop it.
        if !attempt.outcome.fulfil(.success(link)) { cancel(peripheral) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value,
              characteristic.uuid == CBUUID(string: TuyaBLEWire.notifyCharacteristic) else { return }
        registry.links[peripheral.identifier]?.sink.yield([UInt8](value))
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = registry.links[peripheral.identifier], let pending = link.pendingWrite else { return }
        link.pendingWrite = nil
        if error == nil { pending.resume() } else { pending.resume(throwing: TuyaBLEError.writeFailed("radio")) }
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard let link = registry.links[peripheral.identifier] else { return }
        let waiters = link.readyWaiters
        link.readyWaiters = []
        for waiter in waiters { waiter(true) }
    }
}
#endif

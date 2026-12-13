import Foundation

// Read-only view of every Tuya advert in range, for diagnostics: devices that are not on the
// account (an unbound fan in pairing mode) appear too. Listens to `TuyaBLETransport.adverts()`
// only; it never connects, pairs or writes.

/// The latest advert heard from one peripheral, decoded, with the raw bytes kept so a layout the
/// decoder does not know yet can still be read from a pasted report.
public struct TuyaBLENearbyDevice: Equatable, Sendable, Identifiable {
    public var id: String { peripheralID }
    public let peripheralID: String
    public let rssi: Int
    public let localName: String?
    public let lastHeard: Date
    public let decoding: TuyaBLEAdvertDecoding
    /// Advertised service UUIDs, as the transport reports them.
    public let serviceUUIDs: [String]
    /// Raw service data as space-separated upper-case hex, by service UUID.
    public let serviceDataHex: [String: String]
    /// Raw manufacturer data (company id included) as hex.
    public let manufacturerDataHex: String?
    /// Protocol 3: the manufacturer flags byte (bit 7 = bound) in hex and binary; nil without one.
    public let flagsText: String?
    /// Protocol 4: the first two FD50 service-data bytes (version/bound nibble, frame control) in hex and binary.
    public let frameControlText: String?
    /// Protocol 4: the first FD50 service-data byte itself (fc0); its bit 3 is the advert's bound bit.
    public let frameControlByte0: UInt8?

    /// Bytes shown as frame control: the version/bound byte and the Security V2 capability byte.
    static let frameControlBytes = 2

    public init(report: TuyaBLEAdvertReport, heardAt: Date) {
        let advert = report.advertisement
        peripheralID = report.peripheralID
        rssi = report.rssi
        localName = advert.localName
        lastHeard = heardAt
        decoding = TuyaBLEAdvertDecoder.decode(advert)
        serviceUUIDs = advert.serviceUUIDs
        serviceDataHex = advert.serviceData.mapValues(Self.hex)
        manufacturerDataHex = advert.manufacturerData.map(Self.hex)
        if advert.serviceData[TuyaBLEWire.advertServiceUUID] != nil, let mfr = advert.manufacturerData,
           mfr.count > TuyaBLEAdvertDecoder.flagsIndex {
            flagsText = Self.bits([mfr[TuyaBLEAdvertDecoder.flagsIndex]])
        } else {
            flagsText = nil
        }
        if let fd50 = advert.serviceData[TuyaBLEWire.advertServiceUUIDNew], fd50.count >= Self.frameControlBytes {
            frameControlText = Self.bits(Array(fd50.prefix(Self.frameControlBytes)))
            frameControlByte0 = fd50[0]
        } else {
            frameControlText = nil
            frameControlByte0 = nil
        }
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    /// "0x48 0x04 = 01001000 00000100": every bit visible, so unknown capability bits show up.
    static func bits(_ bytes: [UInt8]) -> String {
        let binary = bytes.map { byte -> String in
            let digits = String(byte, radix: 2)
            return String(repeating: "0", count: UInt8.bitWidth - digits.count) + digits
        }
        return bytes.map { String(format: "0x%02X", $0) }.joined(separator: " ") + " = " + binary.joined(separator: " ")
    }

    // MARK: - Decoded fields

    public var deviceUUID: String? {
        switch decoding {
        case .supported(let info): return info.deviceUUID
        case .protocol4(let info): return info.deviceUUID
        default: return nil
        }
    }

    public var protocolVersion: UInt8? {
        switch decoding {
        case .supported(let info): return info.protocolVersion
        case .protocol4, .protocol4Incomplete, .unsupported(.compressedIdentity): return TuyaBLEWire.protocolVersion4
        case .unsupported(.protocolVersion(let version)): return version
        default: return nil
        }
    }

    /// The advert's own bound flag (protocol 4 firmware does not always keep it current).
    public var bound: Bool? {
        switch decoding {
        case .supported(let info): return info.bound
        case .protocol4(let info): return info.bound
        default: return nil
        }
    }

    public var securityV2Supported: Bool? {
        if case .protocol4(let info) = decoding { return info.securityV2Supported }
        return nil
    }

    public var securityV2Enabled: Bool? {
        if case .protocol4(let info) = decoding { return info.securityV2Enabled }
        return nil
    }

    /// Protocol 4: the raw product bytes of the FD50 service data (see `TuyaBLEV4AdvertInfo.productIDRaw`).
    public var productIDRaw: [UInt8]? {
        if case .protocol4(let info) = decoding { return info.productIDRaw }
        return nil
    }

    /// Protocol 4: fc0 as "0x4B".
    public var frameControlByte0Text: String? {
        frameControlByte0.map { String(format: "0x%02X", $0) }
    }

    /// Protocol 4: the bound bit read from the raw fc0, so it shows even when the advert did not decode.
    /// Nil without an FD50 record (then `bound` is the decoder's).
    public var advertBoundBit: Bool? {
        frameControlByte0.map { $0 & TuyaBLEAdvertDecoder.v4BoundBit != 0 }
    }

    /// The decoder's verdict as a short identifier, with the reason when it gave up
    /// (for example `unsupported(protocolVersion(5))` or `undecodable(decrypt)`).
    public var kind: String {
        switch decoding {
        case .notTuya: return "notTuya"
        case .supported: return "supported"
        case .protocol4: return "protocol4"
        case .protocol4Incomplete: return "protocol4Incomplete"
        case .unsupported(let reason): return "unsupported(\(reason))"
        case .undecodable(let stage): return "undecodable(\(stage))"
        }
    }
}

/// Keeps the latest report per peripheral. Feed it with `ingest` or let `run` consume a transport.
public actor TuyaBLENearbyScan {
    private var latest: [String: TuyaBLENearbyDevice] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public func ingest(_ report: TuyaBLEAdvertReport) {
        latest[report.peripheralID] = TuyaBLENearbyDevice(report: report, heardAt: now())
    }

    /// Strongest signal first; equal signals in peripheral id order, so the list does not shuffle.
    public func devices() -> [TuyaBLENearbyDevice] {
        latest.values.sorted { $0.rssi != $1.rssi ? $0.rssi > $1.rssi : $0.peripheralID < $1.peripheralID }
    }

    public func clear() { latest = [:] }

    /// Listens until the transport's stream ends or the calling task is cancelled (which stops
    /// the radio scan), reporting the sorted list after every advert.
    public func run(transport: TuyaBLETransport, onChange: @Sendable ([TuyaBLENearbyDevice]) async -> Void) async {
        for await report in transport.adverts() {
            ingest(report)
            await onChange(devices())
        }
    }
}

/// Plain-text report of what was heard, for pasting into a bug report.
public enum TuyaBLENearbyReport {
    /// `knownNames` maps a device uuid to the name it has on the account.
    public static func diagnosticsText(devices: [TuyaBLENearbyDevice], knownNames: [String: String] = [:],
                                       generatedAt: Date = Date(),
                                       ownership: [String: TuyaBLEOwnershipCheck] = [:]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines = ["nearby-bluetooth report",
                     "generated: \(formatter.string(from: generatedAt))",
                     "devices: \(devices.count)"]
        for (index, device) in devices.enumerated() {
            lines.append("")
            lines.append("[\(index + 1)] name: \(device.localName ?? "-")")
            lines.append(contentsOf: detailLines(device, knownNames: knownNames))
            if let check = ownership[device.id] {
                lines.append("  ownership bind status: \(check.bindStatus)")
                lines.append("  ownership reset key: \(check.resetKey)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Every decoded and raw field of one device, one per line (what the screen shows when a row is opened).
    public static func detailLines(_ device: TuyaBLENearbyDevice, knownNames: [String: String] = [:]) -> [String] {
        var lines = ["  peripheral: \(device.peripheralID)",
                     "  rssi: \(device.rssi)",
                     "  last heard: \(ISO8601DateFormatter().string(from: device.lastHeard))",
                     "  decoded: \(device.kind)"]
        if let uuid = device.deviceUUID {
            lines.append("  device uuid: \(uuid)")
            lines.append("  on account: \(knownNames[uuid].map { "yes (\($0))" } ?? "no")")
        }
        if let version = device.protocolVersion { lines.append("  protocol version: \(version)") }
        if let bound = device.bound { lines.append("  bound flag: \(bound)") }
        if let supported = device.securityV2Supported { lines.append("  security v2 supported: \(supported)") }
        if let enabled = device.securityV2Enabled { lines.append("  security v2 enabled: \(enabled)") }
        if let flags = device.flagsText { lines.append("  v3 flags byte: \(flags)") }
        if let control = device.frameControlText { lines.append("  v4 frame control: \(control)") }
        if !device.serviceUUIDs.isEmpty { lines.append("  service uuids: \(device.serviceUUIDs.joined(separator: ", "))") }
        for (uuid, hex) in device.serviceDataHex.sorted(by: { $0.key < $1.key }) {
            lines.append("  service data \(uuid): \(hex)")
        }
        lines.append("  manufacturer data: \(device.manufacturerDataHex ?? "none")")
        return lines
    }
}

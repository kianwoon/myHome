import Foundation

/// Every wording key of the one table (Resources/Localizable.xcstrings). Mac, iPhone and iPad
/// resolve their words only through these, so a sentence is written once.
public enum ReachKey: String, Sendable, CaseIterable {
    case checking = "reach.checking"
    case notResponding = "reach.notResponding"
    case lastReport = "reach.lastReport"
    case wasValue = "reach.wasValue"
    case unknown = "reach.unknown"
    case connected = "reach.connected"
    case bluetoothDevice = "reach.bluetoothDevice"
    case factWifi = "reach.fact.wifi"
    case factCloud = "reach.fact.cloud"
    case factBluetooth = "reach.fact.bluetooth"
    case tapResultFailed = "reach.tapResult.failed"
    case tapResultSentNotConfirmed = "reach.tapResult.sentNotConfirmed"
    case tryCloser = "reach.try.closer"
    case tryRejoin = "reach.try.rejoin"
    case tryUsePhone = "reach.try.usePhone"
    case turnOn = "reach.turnOn"
    case turnOff = "reach.turnOff"
    case tileQuiet = "reach.tile.quiet"
    case tileNoResponse = "reach.tile.noResponse"
    case trying = "reach.trying"
    case countUnknown = "reach.count.unknown"
    // Pieces the lines above are built from.
    case powerOn = "reach.power.on"
    case powerOff = "reach.power.off"
    case valueOn = "reach.value.on"
    case valueOff = "reach.value.off"
    case whenAtLastReport = "reach.when.atLastReport"
    case pathLAN = "reach.path.lan"
    case pathCloud = "reach.path.cloud"
    case pathBluetooth = "reach.path.bluetooth"
    case wifiAnswered = "reach.wifi.answered"
    case cloudOnline = "reach.cloud.online"
    case cloudOffline = "reach.cloud.offline"
    case cloudOfflineReport = "reach.cloud.offlineReport"
    case bluetoothHeard = "reach.bluetooth.heard"
    case bluetoothHeardHere = "reach.bluetooth.heardHere"
    case bluetoothNotHeardHere = "reach.bluetooth.notHeardHere"
    case thisMac = "reach.device.mac"
    // Page labels, the same on every app.
    case sectionConnection = "reach.section.connection"
    case checkAgain = "reach.checkAgain"
    case whatToTry = "reach.whatToTry"
    case hideFromHome = "reach.hideFromHome"
}

/// One argument of a wording key: text already formatted for the reader, or a count.
public enum ReachArg: Sendable, Equatable {
    case text(String)
    case number(Int)
}

/// A wording key with its arguments. The apps show `string`; nothing else builds sentences.
public struct ReachText: Sendable, Equatable {
    public let key: ReachKey
    public let args: [ReachArg]

    public init(_ key: ReachKey, _ args: [ReachArg] = []) {
        self.key = key
        self.args = args
    }

    /// The sentence in the reader's language, through the package's own string table.
    public var string: String { string(locale: .current) }

    /// The sentence with numbers formatted for `locale`.
    public func string(locale: Locale) -> String {
        let format = ReachCatalog.format(for: key)
        guard !args.isEmpty else { return format }
        let values: [CVarArg] = args.map {
            switch $0 {
            case .text(let text): return text as NSString
            case .number(let number): return number
            }
        }
        return String(format: format, locale: locale, arguments: values)
    }
}

/// Looks up a key in this package's string table. A compiled table (Xcode builds, the app
/// bundle) is used first; where the bundle holds the raw catalog only (command-line SwiftPM
/// copies it uncompiled), the catalog's source-language text is read from that file.
enum ReachCatalog {
    static func format(for key: ReachKey) -> String {
        let looked = Bundle.module.localizedString(forKey: key.rawValue, value: nil, table: nil)
        if looked != key.rawValue { return looked }
        return raw[key.rawValue] ?? key.rawValue
    }

    /// Every key of the catalog file, for the "every key exists" check.
    static var catalogKeys: Set<String> { Set(raw.keys) }

    private static let raw: [String: String] = {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any] else { return [:] }
        let language = root["sourceLanguage"] as? String ?? ""
        var table: [String: String] = [:]
        for (key, entry) in strings {
            let unit = ((entry as? [String: Any])?["localizations"] as? [String: Any])?[language] as? [String: Any]
            if let value = (unit?["stringUnit"] as? [String: Any])?["value"] as? String { table[key] = value }
        }
        return table
    }()
}

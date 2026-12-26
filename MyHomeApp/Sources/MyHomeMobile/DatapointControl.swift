import Foundation
import PlugTimer
import TuyaCloud

/// One datapoint of a device as the page shows it, derived purely from the
/// product spec: its type decides the control, its access mode decides whether
/// the control is editable. Nothing is keyed on a device or product; the one kind a
/// type cannot tell, a plug's timers, is recognised by the PlugTimer library.
struct DatapointControl: Identifiable, Equatable {
    enum Kind: Equatable {
        case boolean
        /// Raw enum strings, in schema order.
        case choice([String])
        case number(TuyaValueRange)
        /// A plug's auto-off setting (a String that holds a switch and a length).
        case autoOff
        /// String, bitmap and anything the page cannot edit: shown read-only.
        case text
    }

    let dpId: String
    let code: String
    let label: String
    let kind: Kind
    let writable: Bool
    var id: String { dpId }

    /// Spec type names the TuyaCloud library normalises to.
    private static let enumType = "Enum"
    private static let valueType = "Value"
    private static let rawType = "Raw"

    /// Every datapoint the page can show, ordered by dp id. Raw dps hold
    /// opaque bytes and are left out; an enum without options or a value
    /// without a usable range falls back to a read-only text row.
    ///
    /// The label is, first found wins: the plist's name for the code (`codeNames`), the name the
    /// owner gave the dp in the Tuya app (`ownerNames`, by dp id), the schema's own name when the
    /// reader can read it, the schema name's on-device translation (`translations`, by schema
    /// name), else the code made readable.
    static func datapoints(from spec: TuyaProductSpec?, codeNames: [String: String] = [:],
                           ownerNames: [String: String] = [:],
                           translations: [String: String] = [:]) -> [DatapointControl] {
        guard let spec = spec else { return [] }
        return spec.spec.compactMap { dpId, dp -> DatapointControl? in
            let timerName = Countdown.isSeconds(code: dp.code, unit: dp.valueRange?.unit) ? Countdown.title(code: dp.code) : nil
            let label = codeNames[dp.code] ?? ownerNames[dpId] ?? timerName
                ?? dp.label(readerLanguage: .reader, translations: translations)
            func make(_ kind: Kind, writable: Bool) -> DatapointControl {
                DatapointControl(dpId: dpId, code: dp.code, label: label, kind: kind, writable: writable)
            }
            func matches(_ name: String) -> Bool { dp.type.caseInsensitiveCompare(name) == .orderedSame }
            if matches(DeviceModel.booleanType) { return make(.boolean, writable: dp.isWritable) }
            if matches(rawType) { return nil }
            if matches(enumType), !dp.enumOptions.isEmpty {
                return make(.choice(dp.enumOptions), writable: dp.isWritable)
            }
            if matches(valueType), let range = dp.valueRange { return make(.number(range), writable: dp.isWritable) }
            if InchingSetting.isInching(code: dp.code), dp.isWritable { return make(.autoOff, writable: true) }
            return make(.text, writable: false)
        }
        .sorted { $0.dpId.localizedStandardCompare($1.dpId) == .orderedAscending }
    }
}

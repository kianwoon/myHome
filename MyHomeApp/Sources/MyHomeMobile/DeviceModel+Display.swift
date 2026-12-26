import Foundation
import TuyaCloud

/// How a datapoint's current value reads on the page.
extension DeviceModel {
    var writableDatapoints: [DatapointControl] { datapoints.filter(\.writable) }

    /// Read-only datapoints that have a value to show.
    var statusDatapoints: [DatapointControl] {
        datapoints.filter { !$0.writable && displayText(for: $0) != nil }
    }

    /// Readable text for the current value; nil when none was read.
    func displayText(for control: DatapointControl) -> String? {
        guard let value = dpValues[control.dpId], !value.isNull else { return nil }
        switch control.kind {
        case .boolean:
            guard let flag = value.boolValue else { return nil }
            return String(localized: flag ? "device.value.on" : "device.value.off")
        case .choice:
            return value.stringValue.map(TuyaDPSpec.readable)
        case .number(let range):
            return value.numberValue.map {
                range.text(raw: Int($0.rounded()), code: control.code, offText: String(localized: "device.value.off"))
            }
        case .text, .autoOff:
            if let flag = value.boolValue { return String(localized: flag ? "device.value.on" : "device.value.off") }
            if let text = value.stringValue { return text }
            if case .int(let number) = value { return String(number) }
            if case .double(let number) = value { return String(number) }
            return nil
        }
    }
}

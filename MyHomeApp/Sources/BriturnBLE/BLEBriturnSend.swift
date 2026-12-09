// Briturn BLE command fan-out, shared by the desktop's BLE-only route / WiFi ->
// BLE fallback and the iOS app, so both send exactly the same 0x3B packets as
// the WiFi path (see BLEManager for the live verification).

import Foundation

extension BLEManager {
    /// Sends one Briturn change to the light behind `id`. Returns false (and
    /// sends nothing) when no live peripheral exists for it, so the caller can
    /// take another transport. Sends are fire-and-forget once accepted.
    ///
    /// Fan-out: power, then colour, then either the CCT packet (white / cct:
    /// brightness folds into it, as on the WiFi path, `cctBrightness` standing
    /// in when the change carries none) or a plain brightness packet.
    @discardableResult
    public func sendBriturn(
        id: String, on: Bool?, color: (red: Int, green: Int, blue: Int)?,
        brightness: Int?, white: Bool, cct: Int?, cctBrightness: Int
    ) -> Bool {
        guard hasPeripheral(id: id) else { return false }
        if let on = on { setPower(id: id, on: on) }
        if let color = color { setColor(id: id, red: color.red, green: color.green, blue: color.blue) }
        if white || cct != nil {
            // `white: true` without a cct means plain warm white (cct 0).
            setCCT(id: id, cct: cct ?? 0, brightness: brightness ?? cctBrightness)
        } else if let brightness = brightness {
            setBrightness(id: id, percent: brightness)
        }
        return true
    }
}

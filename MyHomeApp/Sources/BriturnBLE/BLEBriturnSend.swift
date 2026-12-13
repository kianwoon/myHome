// Briturn BLE command fan-out, shared by the desktop's BLE-only route / WiFi ->
// BLE fallback and the iOS app, so both send exactly the same 0x3B packets as
// the WiFi path (see BLEManager for the live verification).

import Foundation

/// Folds the acks of several writes into one result: true once all `expected` reported true,
/// false as soon as one reports false. The result is given exactly once; later reports are ignored.
final class BLEDeliveryAggregate: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var finished = false
    private let completion: (Bool) -> Void

    init(expected: Int, completion: @escaping (Bool) -> Void) {
        remaining = expected
        self.completion = completion
    }

    func report(_ ok: Bool) {
        lock.lock()
        let result: Bool?
        if finished {
            result = nil
        } else if !ok {
            finished = true
            result = false
        } else {
            remaining -= 1
            finished = remaining <= 0
            result = finished ? true : nil
        }
        lock.unlock()
        if let result { completion(result) }
    }
}

extension BLEManager {
    /// Sends one Briturn change to the light behind `id`. Returns false (and
    /// sends nothing) when no live peripheral exists for it, so the caller can
    /// take another transport. `delivered` (main queue) reports later whether
    /// every write of the change was acknowledged; it is not called when this
    /// returns false.
    ///
    /// Fan-out: power, then colour, then either the CCT packet (white / cct:
    /// brightness folds into it, as on the WiFi path, `cctBrightness` standing
    /// in when the change carries none) or a plain brightness packet.
    @discardableResult
    public func sendBriturn(
        id: String, on: Bool?, color: (red: Int, green: Int, blue: Int)?,
        brightness: Int?, white: Bool, cct: Int?, cctBrightness: Int,
        delivered: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard hasPeripheral(id: id) else { return false }
        let sendsLook = white || cct != nil || brightness != nil
        let writes = (on == nil ? 0 : 1) + (color == nil ? 0 : 1) + (sendsLook ? 1 : 0)
        var report: ((Bool) -> Void)?
        if let delivered {
            if writes == 0 {
                delivered(true)
            } else {
                let aggregate = BLEDeliveryAggregate(expected: writes, completion: delivered)
                report = { aggregate.report($0) }
            }
        }
        if let on = on { setPower(id: id, on: on, delivered: report) }
        if let color = color { setColor(id: id, red: color.red, green: color.green, blue: color.blue, delivered: report) }
        if white || cct != nil {
            // `white: true` without a cct means plain warm white (cct 0).
            setCCT(id: id, cct: cct ?? 0, brightness: brightness ?? cctBrightness, delivered: report)
        } else if let brightness = brightness {
            setBrightness(id: id, percent: brightness, delivered: report)
        }
        return true
    }
}

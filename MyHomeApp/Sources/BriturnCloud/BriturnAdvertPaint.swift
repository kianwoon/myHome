import Foundation

/// Whether a Bluetooth advert may replace what a light's row shows. Pure, so
/// `swift test` covers the rule the iOS model applies to every advert.
public enum BriturnAdvertPaint {
    /// What an advert says on top of the last reading. A compact advert carries the power alone
    /// (every channel zero), so it changes only the power of a reading that has levels; any other
    /// advert, or one with no such reading to keep, stands as it is.
    public static func merged(advert: BriturnState, reading: BriturnState?) -> BriturnState {
        guard advert.brightnessPercent == nil, let reading, reading.brightnessPercent != nil else { return advert }
        return BriturnState(on: advert.on, rawPower: advert.rawPower, mode: reading.mode, r: reading.r,
                            g: reading.g, b: reading.b, w: reading.w, cool: reading.cool,
                            firmware: reading.firmware)
    }

    /// - Parameters:
    ///   - advert: the state the light just broadcast.
    ///   - shown: the power the row shows now (nil: unknown).
    ///   - reading: the last real reading the row holds (cloud or advert); nil when none.
    ///   - readingViaBLE: `reading` came from an advert rather than the cloud.
    ///   - cloudOnline: the cloud lists the light online.
    ///   - cloudSilent: the cloud just answered nothing for this light.
    ///   - heardSinceCommand: the advert was heard after the light's last command (true when
    ///     it was never commanded). A cached advert from before can still say the old power.
    ///
    /// A cloud reading of an online light normally wins over adverts. But when
    /// the shown power differs from the last reading, it is a value nobody has
    /// read back (a command's optimistic one, or one cleared after a failed
    /// send), and an advert the light sent since is the truth.
    public static func shouldPaint(advert: BriturnState, shown: Bool?, reading: BriturnState?,
                                   readingViaBLE: Bool, cloudOnline: Bool, cloudSilent: Bool,
                                   heardSinceCommand: Bool) -> Bool {
        let unconfirmed = heardSinceCommand && reading != nil && shown != reading?.on
        guard cloudSilent || reading == nil || readingViaBLE || !cloudOnline || unconfirmed else { return false }
        return reading != advert || !readingViaBLE || unconfirmed
    }
}

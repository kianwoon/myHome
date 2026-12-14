import Foundation

/// Whether a Bluetooth advert may replace what a light's row shows. Pure, so
/// `swift test` covers the rule the iOS model applies to every advert.
public enum BriturnAdvertPaint {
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

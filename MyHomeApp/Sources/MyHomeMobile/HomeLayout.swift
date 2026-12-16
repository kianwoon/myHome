import Foundation

/// Layout numbers and icon tables for the Home / Rooms screens, read from the
/// plist's `home` dictionary. Nothing is defaulted in code, except that an
/// absent `speakerIcon` (a plist older than speaker support) reads as `genericDeviceIcon`,
/// and absent `tileMinWidth` / `roomCardMinWidth` keep the fixed column counts on iPad.
struct HomeLayout: Decodable, Equatable, Sendable {
    /// Columns of the Rooms tab's room-card grid.
    let roomGridColumns: Int
    /// Columns of every device-tile grid (room detail, favorites).
    let tileGridColumns: Int
    let tileMinHeight: Double
    /// Narrowest a device tile / room card may get in regular width (iPad), where the grids
    /// fit as many columns as that allows. Optional so an older plist keeps decoding; when
    /// absent the fixed column counts above apply at every width.
    let tileMinWidth: Double?
    let roomCardMinWidth: Double?
    /// Widest the account / sign-in cards grow (iPad); centred beyond it. Optional: absent = full width.
    let formMaxWidth: Double?
    let gridSpacing: Double
    let cornerRadius: Double
    /// Width of one chip in the "On now" strip.
    let onNowChipWidth: Double
    /// Briturn colour wheel: widest it grows, and its drag knob's diameter.
    let briturnWheelSize: Double
    let briturnKnobSize: Double
    /// Colour stops around the wheel's hue gradient.
    let briturnHueSteps: Int
    /// Opacity of the Briturn controls while disabled (busy, off or offline).
    let briturnDisabledOpacity: Double
    /// Briturn brightness bar: width, height and corner radius.
    let briturnBarWidth: Double
    let briturnBarHeight: Double
    let briturnBarCornerRadius: Double
    /// Seconds a light control waits after the last touch before sending.
    let briturnSendDebounceSeconds: Double
    /// Brightness change (percent) between haptic ticks while dragging the bar.
    let briturnHapticStepPercent: Int
    /// Bluetooth for Briturn lights: how many seconds after its last advert a light still counts as
    /// in range, both for sending to it over Bluetooth and for trusting its advert state. Optional so
    /// an older plist keeps decoding; when absent Bluetooth is not used and lights go over the cloud only.
    let briturnBLEHeardSeconds: Double?
    /// Seconds a Bluetooth link to a light is held after the last command, so the next tap skips the
    /// reconnect. Optional; absent keeps the library default.
    let briturnBLEIdleSeconds: Double?
    /// Seconds a Bluetooth write waits for the light's acknowledgement before it counts as not
    /// delivered (and the command is retried through the cloud). Optional; absent keeps the library default.
    let briturnBLEAckSeconds: Double?
    /// SF Symbol for a device whose category and spec match nothing below.
    let genericDeviceIcon: String
    /// SF Symbol for a Briturn light group.
    let lightGroupIcon: String
    /// SF Symbol for a KEF or Google Cast speaker. Optional so a plist written before speakers
    /// existed keeps decoding; `genericDeviceIcon` stands in when it is absent.
    let speakerIcon: String?
    /// SF Symbol for a room with no device icon to borrow.
    let roomIcon: String
    /// Tuya product category code -> SF Symbol.
    let categoryIcons: [String: String]
    /// Product-spec dp code -> SF Symbol, consulted when the category has none.
    let specCodeIcons: [String: String]
    /// Tuya product category code -> device type name, for the Rooms tab's "Types" grouping.
    /// Several codes may share a name. Optional so an older plist keeps decoding; a device
    /// whose category has no entry is listed under "Other".
    let categoryTypes: [String: String]?
    /// Type name (a `categoryTypes` value) -> its singular, for counts of one on room cards
    /// ("1 fan · 2 plugs"). Optional: a type with no entry reads "Fans ×1".
    let categoryTypeSingular: [String: String]?
    /// Type name (a `categoryTypes` value) -> a system colour name (yellow, teal, green, indigo,
    /// purple, blue, mint, cyan, orange, pink, brown, gray, red) for the icon of an item of that
    /// type that is on. Optional: absent, or a type with no entry, takes the theme's fallback colour.
    let typeColours: [String: String]?
    /// A system colour name for the icon of a KEF or Google Cast speaker that is on (speakers have no
    /// `categoryTypes` name to key `typeColours` by). Optional: absent takes the theme's fallback colour.
    let speakerColour: String?
    /// Product-spec dp codes that carry a device's battery level (a Value dp; its own range
    /// is 0 to full), tried in order. Optional: absent = no battery shown on tiles.
    let batteryCodes: [String]?
    /// Optional dp code -> the name to show for that datapoint, applied before the owner's Tuya
    /// app names and the schema's own name. Absent = none.
    let datapointNames: [String: String]?
    /// Product-spec dp codes that carry an open/close position (a Value dp, read against its own
    /// range), tried in order. Optional: absent = no device reads open or closed.
    let positionCodes: [String]?
    /// Position percent at or below which a positioned device (a curtain) reads closed; above it, open.
    /// Optional: absent = no device reads open or closed.
    let closedAtPercent: Double?
    /// True when the motor reports 100 for closed (the dp counts closed, not open). Optional: absent = false.
    let positionInverted: Bool?
    /// Optional action dps: a writable enum dp code -> the read-only dp code shown beside it as live
    /// status ("" = none). An action's options are momentary buttons (confirm, one send, no confirm
    /// or resend loop), never a selection. Absent = no action dps.
    let actionCodes: [String: String]?
    /// Battery percent at or below which a tile flags the battery as low. Optional: absent = never flagged.
    let batteryLowPercent: Int?
    /// SF Symbols beside a tile's battery level, normal and low. Optional: absent = the number alone.
    let batteryIcon: String?
    let batteryLowIcon: String?
    /// SF Symbol in a tile's red "offline" badge. Optional: absent = the words alone.
    let offlineIcon: String?
    /// SF Symbol on an "On now" card's turn-off button. Optional: absent = the word "Off".
    let offIcon: String?
    /// How a device with several boolean controls picks its power control.
    let primaryPowerRule: PrimaryPowerRule

    /// Throws the offending key name when a number is out of range.
    func validate() throws {
        let counts: [(CodingKeys, Int)] = [(.roomGridColumns, roomGridColumns), (.tileGridColumns, tileGridColumns)]
        for (key, value) in counts where value < 1 { throw AppConfig.Failure.invalid(key.rawValue) }
        if briturnHueSteps < 2 { throw AppConfig.Failure.invalid(CodingKeys.briturnHueSteps.rawValue) }
        if !(0...1).contains(briturnDisabledOpacity) {
            throw AppConfig.Failure.invalid(CodingKeys.briturnDisabledOpacity.rawValue)
        }
        if briturnHapticStepPercent < 1 { throw AppConfig.Failure.invalid(CodingKeys.briturnHapticStepPercent.rawValue) }
        let sizes: [(CodingKeys, Double)] = [
            (.briturnWheelSize, briturnWheelSize), (.briturnKnobSize, briturnKnobSize),
            (.briturnBarWidth, briturnBarWidth), (.briturnBarHeight, briturnBarHeight),
            (.briturnBarCornerRadius, briturnBarCornerRadius),
            (.briturnSendDebounceSeconds, briturnSendDebounceSeconds),
            (.tileMinHeight, tileMinHeight), (.onNowChipWidth, onNowChipWidth),
            (.gridSpacing, gridSpacing), (.cornerRadius, cornerRadius)]
        for (key, value) in sizes where value < 0 { throw AppConfig.Failure.invalid(key.rawValue) }
        let optionalSizes: [(CodingKeys, Double?)] = [
            (.tileMinWidth, tileMinWidth), (.roomCardMinWidth, roomCardMinWidth), (.formMaxWidth, formMaxWidth)]
        for (key, value) in optionalSizes where (value ?? 0) < 0 { throw AppConfig.Failure.invalid(key.rawValue) }
        if let heard = briturnBLEHeardSeconds, heard <= 0 {
            throw AppConfig.Failure.invalid(CodingKeys.briturnBLEHeardSeconds.rawValue)
        }
        if let idle = briturnBLEIdleSeconds, idle <= 0 {
            throw AppConfig.Failure.invalid(CodingKeys.briturnBLEIdleSeconds.rawValue)
        }
        if let ack = briturnBLEAckSeconds, ack <= 0 {
            throw AppConfig.Failure.invalid(CodingKeys.briturnBLEAckSeconds.rawValue)
        }
        let symbols: [(CodingKeys, String)] = [
            (.genericDeviceIcon, genericDeviceIcon), (.lightGroupIcon, lightGroupIcon), (.roomIcon, roomIcon)]
        for (key, value) in symbols where value.isEmpty { throw AppConfig.Failure.invalid(key.rawValue) }
        if speakerIcon?.isEmpty == true { throw AppConfig.Failure.invalid(CodingKeys.speakerIcon.rawValue) }
        if categoryTypes?.values.contains(where: \.isEmpty) == true {
            throw AppConfig.Failure.invalid(CodingKeys.categoryTypes.rawValue)
        }
        if categoryTypeSingular?.contains(where: { $0.key.isEmpty || $0.value.isEmpty }) == true {
            throw AppConfig.Failure.invalid(CodingKeys.categoryTypeSingular.rawValue)
        }
        if typeColours?.contains(where: { $0.key.isEmpty || GlowTheme.systemColour(named: $0.value) == nil }) == true {
            throw AppConfig.Failure.invalid(CodingKeys.typeColours.rawValue)
        }
        if let name = speakerColour, GlowTheme.systemColour(named: name) == nil {
            throw AppConfig.Failure.invalid(CodingKeys.speakerColour.rawValue)
        }
        if batteryCodes?.contains(where: \.isEmpty) == true { throw AppConfig.Failure.invalid(CodingKeys.batteryCodes.rawValue) }
        if datapointNames?.contains(where: { $0.key.isEmpty || $0.value.isEmpty }) == true {
            throw AppConfig.Failure.invalid(CodingKeys.datapointNames.rawValue)
        }
        if positionCodes?.contains(where: \.isEmpty) == true { throw AppConfig.Failure.invalid(CodingKeys.positionCodes.rawValue) }
        if actionCodes?.keys.contains(where: \.isEmpty) == true { throw AppConfig.Failure.invalid(CodingKeys.actionCodes.rawValue) }
        if let closed = closedAtPercent, !(0...100).contains(closed) {
            throw AppConfig.Failure.invalid(CodingKeys.closedAtPercent.rawValue)
        }
        if let low = batteryLowPercent, !(0...100).contains(low) {
            throw AppConfig.Failure.invalid(CodingKeys.batteryLowPercent.rawValue)
        }
        if batteryIcon?.isEmpty == true { throw AppConfig.Failure.invalid(CodingKeys.batteryIcon.rawValue) }
        if batteryLowIcon?.isEmpty == true { throw AppConfig.Failure.invalid(CodingKeys.batteryLowIcon.rawValue) }
        if offlineIcon?.isEmpty == true { throw AppConfig.Failure.invalid(CodingKeys.offlineIcon.rawValue) }
        if offIcon?.isEmpty == true { throw AppConfig.Failure.invalid(CodingKeys.offIcon.rawValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case roomGridColumns, tileGridColumns, tileMinHeight, tileMinWidth, roomCardMinWidth, formMaxWidth, gridSpacing, cornerRadius, onNowChipWidth
        case briturnWheelSize, briturnKnobSize, briturnHueSteps, briturnDisabledOpacity
        case briturnBarWidth, briturnBarHeight, briturnBarCornerRadius
        case briturnSendDebounceSeconds, briturnHapticStepPercent, briturnBLEHeardSeconds
        case briturnBLEIdleSeconds, briturnBLEAckSeconds
        case genericDeviceIcon, lightGroupIcon, speakerIcon, roomIcon, categoryIcons, specCodeIcons, categoryTypes, categoryTypeSingular, typeColours, speakerColour
        case positionCodes, closedAtPercent, positionInverted, actionCodes
        case batteryCodes, datapointNames, batteryLowPercent, batteryIcon, batteryLowIcon, offlineIcon, offIcon
        case primaryPowerRule
    }
}

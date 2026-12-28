// Shared pieces of the native Mac window: page selection, row state, the icon
// badge, the row label and section header. Every page, row and the inspector
// draw through these so the window has one look.
import SwiftUI
import MyHomeCore
import KEFControl
import CastControl

/// What the sidebar selects.
enum HomePage: Hashable {
    case overview
    case scenes
    case scheduler
    case room(String)
    case type(DeviceGroup)
}

/// How a row reads at a glance.
enum HomeRowState: Equatable {
    case lit(Color)    // a light that is on, in its own colour
    case on
    case off
    case unavailable   // not responding: shown in red text, controls disabled
}

extension HomeLayout {
    /// The app's layout: Briturn lights form groups, KEF and Cast are speakers.
    static let app = HomeLayout(
        groupedLightCategories: [DeviceGroup.briturnCategory],
        speakerCategories: [KEFProtocol.category, CastProtocol.category]
    )
}

extension DeviceGroup {
    /// The roster category the Briturn group claims (same source as `contains`).
    static let briturnCategory = "briturn"
}

extension HomeSection {
    var title: String {
        switch self {
        case .lights: return "Lights"
        case .power: return "Power"
        case .fanAndCurtain: return "Fan and curtain"
        case .climate: return "Climate"
        case .speakers: return "Speakers"
        case .other: return "Other"
        }
    }
}

extension DeviceStore {
    /// One rule for on / unavailable, shared by every page and the sort order.
    func isOn(_ device: Device) -> Bool { homeIsOn(device) }

    func isUnavailable(_ device: Device) -> Bool {
        if isCast(device) || isKEF(device) { return reachability(for: device) == .offline }
        // A plain Tuya device is never greyed out for being unreachable (R3): its tap tries every path.
        if isPlainTuya(device) { return false }
        let isBriturnLight = device.category.lowercased() == DeviceGroup.briturnCategory
        let cloudRed = cloudOnline[device.id] == false
            && !(isBriturnLight && reachability(for: device) == .bluetooth)
            && !answeredOnLAN(device)
        return !isControllable(for: device) || cloudRed
    }

    func isOn(_ entry: HomeEntry) -> Bool { entry.members.contains { isOn($0) } }

    /// Whether "Turn Room Off" switches this row off: it is on, or a Tuya device in it has no confirmed value.
    func turnsOffWithRoom(_ entry: HomeEntry) -> Bool { entry.members.contains { homeTurnsOffWithRoom($0) } }

    func isUnavailable(_ entry: HomeEntry) -> Bool { entry.members.allSatisfy { isUnavailable($0) } }

    /// Row title: a group's name, or the device's display title.
    func title(for entry: HomeEntry) -> String {
        switch entry {
        case .lightGroup(let name, _): return name
        case .device(let device): return displayTitle(for: device)
        }
    }

    /// Number of devices in a room (lights counted one by one), for sidebar counts.
    func deviceCount(inRoom room: String) -> Int {
        HomeLayout.app.entries(devices).filter { $0.room == room }.reduce(0) { $0 + $1.members.count }
    }
}

/// Round icon badge, the tile's lit icon: filled in the light's colour when lit, in its type's colour
/// when on (the accent without a kind), grey when off; the glyph in the contrast ink on a filled badge.
struct HomeIconBadge: View {
    let systemName: String
    let state: HomeRowState
    var diameter: CGFloat = 28
    /// The type of what the badge stands for; its colour fills the badge while on.
    var kind: DeviceKind? = nil

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: diameter * 0.5, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(fill))
            .accessibilityHidden(true)
    }

    /// The colour that fills a badge that is lit or on; nil when off.
    private var onColour: Color? {
        switch state {
        case .lit(let colour): return colour
        case .on: return kind?.statusColour ?? .accentColor
        case .off, .unavailable: return nil
        }
    }

    private var fill: AnyShapeStyle { onColour.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.quaternary) }

    private var foreground: AnyShapeStyle { onColour.map { AnyShapeStyle($0.contrastInk) } ?? AnyShapeStyle(.secondary) }
}

/// Icon, name and one state line. Rows add their control after this.
struct HomeRowLabel: View {
    let systemName: String
    let state: HomeRowState
    let title: String
    let subtitle: String
    /// Battery percent (0...100); nil hides the battery reading.
    var battery: Double? = nil
    /// The item's type, whose colour fills the badge while on.
    var kind: DeviceKind? = nil

    var body: some View {
        HStack(spacing: 10) {
            HomeIconBadge(systemName: systemName, state: state, kind: kind)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                HStack(spacing: 8) {
                    Text(subtitle)
                        .foregroundStyle(state == .unavailable ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                    if let battery { HomeBatteryLabel(percent: battery) }
                }
                .font(.caption)
                .lineLimit(1)
            }
        }
    }
}

/// A battery glyph filled to the level and the percent; red at or below the configured low level.
struct HomeBatteryLabel: View {
    let percent: Double
    /// Its colour while not low; on glass, `homeGlassSubtext`.
    var ink: Color = .secondary

    private var low: Bool {
        MacTheme.readingRules?.batteryLowPercent.map { percent <= $0 } ?? false
    }

    var body: some View {
        Label {
            Text("\(Int(percent.rounded()))%")
        } icon: {
            Image(systemName: "battery.100percent", variableValue: percent / 100)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(low ? Color.red : ink)
        .accessibilityLabel("Battery \(Int(percent.rounded())) percent")
    }
}

extension DeviceStore {
    /// Whether a cover is open, by the configured position rules; nil when unknown or not configured.
    func isOpen(_ device: Device) -> Bool? {
        guard device.kind == .curtain, let rules = MacTheme.readingRules else { return nil }
        return state(for: device).isOpen(rules)
    }

    /// "Closed", "Open" or "40% open" for a cover with a reading; nil without one (iPhone/iPad wording).
    func positionText(_ device: Device) -> String? {
        guard let rules = MacTheme.readingRules, let open = isOpen(device),
              let percent = state(for: device).openPercent(rules) else { return nil }
        if !open { return "Closed" }
        let value = Int(percent.rounded())
        return value >= 100 ? "Open" : "\(value)% open"
    }

    /// Battery percent by the configured battery codes; nil when the device reports none.
    func batteryPercent(_ device: Device) -> Double? {
        MacTheme.readingRules.flatMap { state(for: device).batteryLevel($0) }
    }
}

/// A page body that fills the detail column: a scrolling stack with side padding.
/// (`Form.formStyle(.grouped)` caps its width, so pages draw their own boxes.)
struct HomePageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) { content }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The grouped-box look at full width: a header above a rounded box whose rows
/// are separated by inset dividers. A row may mark itself selected.
struct HomeGroupBox<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HomeSectionHeader(title: title, detail: detail)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

/// One row inside a HomeGroupBox: padding, an inset divider above it (unless
/// first) and the accent-tinted background of a selected native list row.
struct HomeBoxRow<Content: View>: View {
    var first = false
    var selected = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if !first { Divider().padding(.leading, 50) }
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        }
    }
}

/// Section header with an optional right-aligned summary ("1 of 3 on").
struct HomeSectionHeader: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let detail { Text(detail).foregroundStyle(.secondary).fontWeight(.regular) }
        }
    }
}

import SwiftUI

/// The top of the iPhone Home screen (Glow): the app name as a small eyebrow, a greeting for the
/// time of day, a summary line with a glowing dot, and the Accounts button on the right. It stands
/// in for the navigation bar's title and toolbar button.
struct HomeHeader: View {
    /// Devices that are on, and the rooms they are in.
    let devicesOn: Int
    let roomsOn: Int
    let onAccounts: () -> Void
    /// The iPad: only the greeting and the summary, larger (the app name and the Accounts button
    /// are the sidebar's brand row and its Accounts button there).
    var regular = false

    private var m: GlowTheme.Metrics.Header { GlowTheme.metrics.header }
    private var pad: GlowTheme.Metrics.Pad.Home { GlowTheme.metrics.pad.home }
    private var greetingSize: Double { regular ? pad.greetingSize : m.greetingSize }
    private var summarySize: Double { regular ? pad.summarySize : m.summarySize }
    private var textSpacing: Double { regular ? pad.textSpacing : m.textSpacing }

    /// The app's display name from the bundle, shown upper case by `textCase`.
    private var appName: String { Self.appName }

    /// The app's display name; the iPad sidebar's brand row shows it too.
    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ""
    }

    private var greeting: LocalizedStringKey {
        LocalizedStringKey(GlowTheme.greetingKey(hour: Calendar.current.component(.hour, from: Date())))
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: textSpacing) {
                if !regular {
                    Text(appName)
                        .font(GlowTheme.font(m.eyebrowSize, .bold))
                        .tracking(m.eyebrowSize * m.eyebrowTracking)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.glow(.textMuted))
                }
                Text(greeting)
                    .font(GlowTheme.font(greetingSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .accessibilityAddTraits(.isHeader)
                summary
            }
            Spacer(minLength: 0)
            if !regular { accounts }
        }
    }

    private var summary: some View {
        HStack(spacing: m.summarySpacing) {
            Circle()
                .fill(Color.glow(.text))
                .frame(width: m.dotSize, height: m.dotSize)
                .shadow(color: Color.glow(.text).opacity(m.dotGlowOpacity), radius: GlowTheme.radius(forBlur: m.dotGlowBlur))
                .accessibilityHidden(true)
            Text(HomeText.summary(devices: devicesOn, rooms: roomsOn))
                .font(GlowTheme.font(summarySize, .regular))
                .foregroundStyle(Color.glow(.textSecondary))
        }
    }

    private var accounts: some View {
        Button(action: onAccounts) {
            Image(systemName: "person")
                .font(.system(size: m.accountsGlyph, weight: .semibold))
                .foregroundStyle(Color.glow(.controlGlyph))
                .frame(width: m.accountsSize, height: m.accountsSize)
                .background(Color.glow(.raised), in: Circle())
                .overlay(Circle().strokeBorder(Color.glow(.raisedBorder), lineWidth: m.accountsBorder))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("home.accounts"))
    }
}

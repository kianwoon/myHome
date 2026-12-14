import SwiftUI

/// The top of the iPad Home screen (Glow): a greeting for the time of day and a summary line with
/// a glowing dot. (The app name and the Accounts button are the sidebar's brand row and its
/// Accounts button there; the iPhone has `PhoneHomeContent`'s own header.)
struct HomeHeader: View {
    /// Devices that are on, and the rooms they are in.
    let devicesOn: Int
    let roomsOn: Int

    private var m: GlowTheme.Metrics.Header { GlowTheme.metrics.header }
    private var pad: GlowTheme.Metrics.Pad.Home { GlowTheme.metrics.pad.home }

    /// The app's display name from the bundle; the iPad sidebar's brand row shows it.
    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ""
    }

    private var greeting: LocalizedStringKey {
        LocalizedStringKey(GlowTheme.greetingKey(hour: Calendar.current.component(.hour, from: Date())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: pad.textSpacing) {
            Text(greeting)
                .font(GlowTheme.font(pad.greetingSize, .heavy))
                .foregroundStyle(Color.glow(.text))
                .accessibilityAddTraits(.isHeader)
            summary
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
                .font(GlowTheme.font(pad.summarySize, .regular))
                .foregroundStyle(Color.glow(.textSecondary))
        }
    }
}

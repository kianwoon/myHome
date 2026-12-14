import SwiftUI

/// The title block of the iPad Home screen (docs/ios27-option-a/iPadHomeOptionA.dc.html): "My Home"
/// and the summary line ("6 devices on in 3 rooms"), straight on the wallpaper. (The app name and
/// the Accounts button are the sidebar's brand row and its Accounts button there; the iPhone has
/// `PhoneHomeContent`'s own header.)
struct HomeHeader: View {
    /// Devices that are on, and the rooms they are in.
    let devicesOn: Int
    let roomsOn: Int

    private var pad: GlowTheme.Metrics.Pad.Home { GlowTheme.metrics.pad.home }

    /// The app's display name from the bundle; the iPad sidebar's brand row shows it.
    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: pad.textSpacing) {
            Text("home.heading")
                .font(GlowTheme.font(pad.titleSize, .bold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            Text(HomeText.summary(devices: devicesOn, rooms: roomsOn))
                .font(GlowTheme.font(pad.summarySize, .medium))
                .wallpaperText(GlowTheme.metrics.phone.summaryOpacity)
        }
    }
}

// Settings shortcut pinned to the bottom of the main window's sidebar, so the
// Settings window is one click away without going through the menu bar.
import AppKit
import SwiftUI

struct SidebarSettingsButton: View {
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            SettingsLink { label }
                .buttonStyle(.plain)
        }
        // No bar material: the sidebar's own wallpaper and tint show through, as in the rows above.
        .help("Open Settings (⌘,)")
    }

    private var label: some View {
        Label("Settings", systemImage: "gearshape")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
    }
}

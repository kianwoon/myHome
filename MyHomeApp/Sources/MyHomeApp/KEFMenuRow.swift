import SwiftUI
import MyHomeCore

/// Compact menu-bar row sharing the window's state and command path.
struct KEFMenuRow: View {
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.openWindow) private var openWindow
    @StateObject private var runner = KEFCommandRunner()
    let device: Device

    private var state: KEFState? { store.kefState(for: device) }
    private var active: Bool { store.kefPower(for: device) == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: DeviceKind.speaker.iconName)
                Text(device.name).lineLimit(1)
                Spacer()
                KEFBadgeView(badge: KEFBadge.of(device, store: store), stale: store.kefFreshness(for: device) == .stale)
            }
            HStack(spacing: 8) {
                Toggle("Power", isOn: Binding(get: { active }, set: { on in Task { await runner.run(.power(on), on: device) } }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                Button { Task { await runner.run(.volume(max((state?.volume ?? 0) - store.kefConfig.volumeStep, 0)), on: device) } } label: { Image(systemName: "minus") }
                    .accessibilityLabel("Volume down")
                Text(state?.volume.map { "\($0)%" } ?? "–").monospacedDigit().frame(minWidth: 36)
                Button {
                    let next = min((state?.volume ?? 0) + store.kefConfig.volumeStep, store.kefVolumeCeiling(for: device))
                    Task { await runner.run(.volume(next), on: device) }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Volume up")
                Button { Task { await runner.run(.mute(!(state?.muted ?? false)), on: device) } } label: {
                    Image(systemName: state?.muted == true ? "speaker.slash.fill" : "speaker.wave.2")
                }
                .accessibilityLabel(state?.muted == true ? "Unmute" : "Mute")
                Spacer()
                Button("Open Details") { openWindow(id: "dashboard"); NSApp.activate(ignoringOtherApps: true) }
                    .controlSize(.small)
            }
            .disabled(store.reachability(for: device) == .offline || state == nil)
            if let error = runner.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
        }
        .padding(.vertical, 4).padding(.horizontal, 4)
    }
}

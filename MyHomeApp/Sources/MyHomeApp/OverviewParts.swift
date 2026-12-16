// baseline-guard:allow new source file, no prior baseline
// Parts of the native window's Overview page: the Scenes row and the Rooms grid.
// Glass cards on the wallpaper, as the iPad's; plain system cards when no look is configured. Scene data and the run action come
// from the same store and SceneRunModel the scene buttons use.
import SwiftUI
import MyHomeCore

/// Card chrome shared by both parts.
private struct OverviewCard: ViewModifier {
    /// How the card wears the glass, as its iPad counterpart does.
    enum Glass {
        /// On the face, for cards inside a `GlassEffectContainer` (scene cards).
        case face
        /// Behind the card, answering the pointer, with no container, so coloured badges keep
        /// their own colours (room cards).
        case background
    }

    let glass: Glass
    @ObservedObject private var clock = DayPhaseClock.shared

    func body(content: Content) -> some View {
        if let look = MacTheme.look {
            // On the wallpaper: the off tile's glass, light by day and dark by night (iPad cards).
            let shape = RoundedRectangle(cornerRadius: look.tile.radius, style: .continuous)
            let padded = content.padding(14)
            Group {
                switch glass {
                case .face: padded.homeGlass(in: shape)
                case .background: padded.background { shape.fill(.clear).homeGlass(in: shape, interactive: true) }
                }
            }
            .environment(\.colorScheme, clock.phase == .day ? .light : .dark)
        } else {
            content
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.quaternary))
        }
    }
}

private extension View {
    func overviewCard(_ glass: OverviewCard.Glass) -> some View { modifier(OverviewCard(glass: glass)) }
}

/// The Scenes row: one card per scene with an icon square, name, action count and a Run button.
struct SceneStrip: View {
    private let controller: DeviceController
    @ObservedObject private var scenes: SceneStore
    @StateObject private var model = SceneRunModel()
    @ObservedObject private var registry = SceneRunRegistry.shared

    /// Tile colours cycle by position: a scene carries no colour of its own.
    private static let tints: [Color] = [.indigo, .purple, .blue, .teal, .orange, .pink]

    @MainActor
    init() {
        let services = AppServices.shared
        controller = services.controller
        _scenes = ObservedObject(wrappedValue: services.scenes)
    }

    var body: some View {
        if !scenes.scenes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scenes").font(.headline)
                // One container for the strip, as the iPad's scene list.
                GlassEffectContainer {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12, alignment: .top)],
                              alignment: .leading, spacing: 12) {
                        ForEach(Array(scenes.scenes.enumerated()), id: \.element.id) { index, scene in
                            card(scene, tint: Self.tints[index % Self.tints.count])
                        }
                    }
                }
                if let result = model.result {
                    Text(result.detailText)
                        .font(.caption)
                        .foregroundStyle(result.allSent ? Color.secondary : Color.orange)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func name(_ scene: HomeScene) -> String { scene.shownTitle }

    private func card(_ scene: HomeScene, tint: Color) -> some View {
        let count = scene.deviceSteps.count
        let running = registry.isRunning(scene.id)
        let blocked = model.isRunning || running || count == 0
        return HStack(spacing: 10) {
            Image(systemName: "play.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let wait = registry.waitState(scene.id) {
                    SceneWaitCountdown(wait: wait)
                } else {
                    Text(name(scene)).font(.callout.weight(.semibold)).lineLimit(1)
                }
                Text("\(count) action\(count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if running {
                ProgressView().controlSize(.small)
                SceneStopButton(sceneId: scene.id, registry: registry)
            } else {
                Button("Run") { model.run(scene, controller: controller) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(blocked)
            }
        }
        .overviewCard(.face)
        .help(count == 0 ? "This scene has no steps yet." : "Run \(scene.displayName)")
    }
}

/// One card per room: icon, name, device counts by kind, and an on / power status line.
struct RoomCardsGrid: View {
    let onSelect: (String) -> Void
    @EnvironmentObject private var store: DeviceStore

    var body: some View {
        let layout = HomeLayout.app
        let rooms = layout.rooms(store.homeDevices)
        if !rooms.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Rooms").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(rooms, id: \.self) { room in
                        let devices = layout.entries(store.homeDevices).filter { $0.room == room }.flatMap(\.members)
                        Button { onSelect(room) } label: { card(room, devices: devices) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func card(_ room: String, devices: [Device]) -> some View {
        let onDevices = devices.filter { store.isOn($0) }
        let onKinds = RoomSummary.kindOrder.filter { kind in onDevices.contains { $0.kind == kind } }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if onKinds.isEmpty {
                    HomeIconBadge(systemName: RoomIcon.icon(for: room), state: .off)
                } else {
                    ForEach(onKinds, id: \.self) { HomeIconBadge(systemName: $0.iconName, state: .on, kind: $0) }
                }
            }
            Text(room).font(.headline).lineLimit(1).padding(.top, 4)
            Text(RoomSummary.text(for: devices))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            Text(status(onDevices))
                .font(.callout.weight(onDevices.isEmpty ? .regular : .semibold))
                .foregroundStyle(onDevices.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .monospacedDigit()
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overviewCard(.background)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// "All off", or "4 on · 208 W" when plugs in the room report power.
    private func status(_ onDevices: [Device]) -> String {
        guard !onDevices.isEmpty else { return "All off" }
        let watts = onDevices.filter { $0.kind == .plug }.compactMap { store.state(for: $0).watts }.reduce(0, +)
        let count = "\(onDevices.count) on"
        return watts > 0 ? "\(count) · \(Int(watts.rounded())) W" : count
    }
}

extension HomeScene {
    /// The scene's title as the window and Settings show it: its name with the first letter upper-cased.
    var shownTitle: String {
        let text = displayName
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

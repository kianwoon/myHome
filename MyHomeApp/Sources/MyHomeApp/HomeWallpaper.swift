// The iPad wallpaper behind the whole Mac window, Day or Night by local time (`dayHours` in
// MacTheme.plist, the same hours and rule as the iPhone and iPad). Text that sits straight on the
// wallpaper is always light; only tiles and glass take the Day (light) or Night (dark) look.
import AppKit
import SwiftUI
import MyHomeCore

/// Day or night now, by the configured local hours. Re-reads at the next change, on wake, and when
/// the clock or time zone changes. Nil when no hours are configured (the system look then applies).
@MainActor
final class DayPhaseClock: ObservableObject {
    static let shared = DayPhaseClock()

    /// Launch override for checking a look without waiting for the clock: `-MyHomeDayPhase night`
    /// (or `day`) as an argument, read through UserDefaults' argument domain.
    static let overrideKey = "MyHomeDayPhase"

    @Published private(set) var phase: DayPhase?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    private init() {
        update()
        let centre = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (centre, .NSSystemClockDidChange), (centre, .NSSystemTimeZoneDidChange),
            (centre, .NSCalendarDayChanged), (workspace, NSWorkspace.didWakeNotification),
        ]
        observers = names.map { centre, name in
            centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    private func update() {
        timer?.invalidate()
        if let forced = UserDefaults.standard.string(forKey: Self.overrideKey),
           let phase = [DayPhase.day, .night].first(where: { "\($0)" == forced }) {
            self.phase = phase
            return
        }
        guard let hours = MacTheme.dayHours else { phase = nil; return }
        let now = Date()
        phase = hours.phase(at: now, calendar: .current)
        let next = hours.nextChange(after: now, calendar: .current)
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

extension MacGlowLook.Channels {
    var color: Color { GlowLook.color(rgb) }
}

/// The window's wallpaper for a phase: the chosen picture under a dark scrim (Settings > Wallpaper,
/// `WallpaperStore`), else the gradient.
struct HomeWallpaper: View {
    let phase: DayPhase
    @ObservedObject private var store = WallpaperStore.shared

    var body: some View {
        if let picture = store.picture, let look = MacTheme.look {
            WallpaperSlice(image: picture)
                .overlay(look.ink.color.opacity(phase == .day ? look.wallpaper.photoDayScrimOpacity
                                                              : look.wallpaper.photoNightScrimOpacity))
        } else {
            WallpaperGradient(phase: phase)
        }
    }
}

/// The wallpaper gradient for a phase, top to bottom, from the configured colours and stops.
struct WallpaperGradient: View {
    let phase: DayPhase

    var body: some View {
        if let wallpaper = MacTheme.look?.wallpaper {
            let colours = phase == .day ? wallpaper.light : wallpaper.dark
            let stops = phase == .day ? wallpaper.lightStops : wallpaper.darkStops
            LinearGradient(stops: zip(colours, stops).map { Gradient.Stop(color: $0.color, location: $1) },
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

/// See `homeWallpaperBar`: the bar's own part of the picture, or the gradient's bottom colour.
private struct WallpaperBar: View {
    let phase: DayPhase?
    @ObservedObject private var store = WallpaperStore.shared

    var body: some View {
        if let phase, let look = MacTheme.look,
           let bottom = (phase == .day ? look.wallpaper.light : look.wallpaper.dark).last {
            let tint = look.sidebarTint
            Group {
                if store.picture != nil { HomeWallpaper(phase: phase) } else { bottom.color }
            }
            .overlay(GlowLook.color(tint.rgb).opacity(phase == .day ? tint.dayOpacity : tint.nightOpacity))
        } else {
            Rectangle().fill(.bar)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Secondary words on glass, as on the iPhone and iPad (`glassSubtext`): the system's grey is made
    /// for plain backgrounds and is hard to read on glass. The system's grey when no look is configured.
    static var homeGlassSubtext: Color {
        MacTheme.look.map { Color.primary.opacity($0.glass.glassSubtextOpacity) } ?? .secondary
    }
}

extension View {
    /// The system's Liquid Glass in `shape`, as the iPad draws it (`glowGlass`): no tint of ours, so the
    /// user's Liquid Glass and Reduce Transparency settings decide the look. Put it on the face itself
    /// when the views sit in a `GlassEffectContainer` (a glass background there is drawn over the
    /// words); `interactive` makes it answer the pointer.
    func homeGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
    }

    /// Light text with a soft shadow, for words drawn straight on the wallpaper (iPad `wallpaperText`).
    @ViewBuilder
    func homeWallpaperText(_ opacity: Double = 1) -> some View {
        if let look = MacTheme.look {
            foregroundStyle(look.paper.color.opacity(opacity))
                .shadow(color: look.ink.color.opacity(look.glass.textShadowOpacity),
                        radius: MacGlowLook.radius(forBlur: look.glass.textShadowBlur), x: 0, y: look.glass.textShadowOffsetY)
        } else {
            self
        }
    }

    /// The sidebar column on the same wallpaper (it draws its own system material otherwise), under
    /// the configured tint so the sidebar reads as its own column.
    @ViewBuilder
    func homeWallpaperSidebar(_ phase: DayPhase?) -> some View {
        if let phase, let look = MacTheme.look {
            let tint = look.sidebarTint
            self.scrollContentBackground(.hidden)
                .background {
                    HomeWallpaper(phase: phase)
                        .overlay(GlowLook.color(tint.rgb).opacity(phase == .day ? tint.dayOpacity : tint.nightOpacity))
                        .ignoresSafeArea()
                }
        } else {
            self
        }
    }

    /// The bottom bar (the command bar): the foot of the wallpaper under the sidebar's tint, in place of
    /// the system bar material (flat grey on the wallpaper). Solid, because the sidebar's foot runs under it.
    func homeWallpaperBar(_ phase: DayPhase?) -> some View {
        background { WallpaperBar(phase: phase) }
    }

    /// A column inside the page (the scene list, or the scene editor with `editor`) on the window's
    /// wallpaper under the sidebar's tint, in place of its own opaque background.
    @ViewBuilder
    func homeTintedColumn(_ phase: DayPhase?, editor: Bool = false) -> some View {
        if let phase, let tint = MacTheme.look?.sidebarTint {
            let opacity = editor ? (phase == .day ? tint.editorDayOpacity : tint.editorNightOpacity)
                                 : (phase == .day ? tint.dayOpacity : tint.nightOpacity)
            self.scrollContentBackground(.hidden)
                .background(GlowLook.color(tint.rgb).opacity(opacity))
        } else {
            self
        }
    }

    /// The wallpaper behind the whole window, with the sidebar, toolbar and page drawn dark (light
    /// words) on it. Tiles pick Day or Night themselves (`HomeTileView`). Without a configured look or
    /// hours the window keeps the system look.
    @ViewBuilder
    func homeWallpaperWindow(_ phase: DayPhase?) -> some View {
        if let phase, MacTheme.look != nil {
            self.background { HomeWallpaper(phase: phase).ignoresSafeArea() }
                .toolbarBackground(.hidden, for: .windowToolbar)
                .preferredColorScheme(.dark)
        } else {
            self
        }
    }
}

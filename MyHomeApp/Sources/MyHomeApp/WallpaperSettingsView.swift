// Settings > Wallpaper: what the main window shows behind every page. The same choices, order and words
// as the iPhone and iPad's Wallpaper sheet, as cards in a native form: "Day and night" (the default), "Your
// photo" (chosen from a file, or dropped on the card), and Apple's wallpapers when this build carries
// them. `WallpaperStore` keeps the choice; sizes come from MacTheme.plist `Glow.wallpaperPicker`.
import AppKit
import MyHomeCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings tabs that something else opens directly.
enum SettingsTab: Hashable {
    case cloud, control, voice, speech, hotkey, aiModels, assistant, scenes, speakers, wallpaper, general
}

@MainActor
final class SettingsNavigator: ObservableObject {
    static let shared = SettingsNavigator()
    @Published var tab: SettingsTab = .cloud
}

/// View > Change Wallpaper…
struct WallpaperCommands: Commands {
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Change Wallpaper…") {
                SettingsNavigator.shared.tab = .wallpaper
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

struct WallpaperSettingsView: View {
    var body: some View {
        Form {
            if let sizes = MacTheme.look?.wallpaperPicker {
                WallpaperChoices(m: sizes)
            } else {
                SettingsFootnote("This build has no wallpaper settings.")
            }
        }
        .formStyle(.grouped)
        .padding(.top, 4)
    }
}

private struct WallpaperChoices: View {
    let m: MacGlowLook.WallpaperPicker
    @ObservedObject private var store = WallpaperStore.shared
    @State private var choosingFile = false
    @State private var dropTargeted = false
    @State private var failed = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: m.spacing, alignment: .top), count: m.columns),
                      spacing: m.spacing) {
                dayNightCard
                photoCard
                ForEach(store.appleWallpapers) { appleCard($0) }
            }
            .padding(.vertical, m.outlineGap + m.outlineWidth)
            HStack {
                if failed { SettingsResultMessage(.failure("That picture could not be used.")) }
                Spacer()
                Button("Choose Photo…") { choosingFile = true }
            }
        } footer: {
            SettingsFootnote("Shown behind every page of the MyHome window. It uses the day picture by day and the night one after dark. The choice is for this Mac only.")
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let file) = result else { return }
            usePhoto { try? Data(contentsOf: file) }
        }
        .fileDialogDefaultDirectory(FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first)
    }

    private func usePhoto(_ read: @escaping @Sendable () -> Data?) {
        Task { failed = !(await store.setPhoto(read)) }
    }

    // MARK: Cards

    private var dayNightCard: some View {
        card(name: "Day and night", detail: "The default", selected: store.choice == .dayNight) {
            store.choose(.dayNight)
        } preview: {
            HStack(spacing: 0) {
                WallpaperGradient(phase: .day)
                WallpaperGradient(phase: .night)
            }
        }
    }

    private var photoCard: some View {
        card(name: "Your photo", detail: store.hasPhoto ? "Choose or drop another" : "Choose or drop a picture",
             selected: store.choice == .photo) {
            if store.hasPhoto { store.choose(.photo) } else { choosingFile = true }
        } preview: {
            if store.hasPhoto, let file = store.photoFile {
                // A new photo has the same file name: the version makes the card read it again.
                WallpaperThumbnail(file: file).id(store.photoVersion)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: m.placeholderGlyph))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
                    .overlay {
                        shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: m.dashWidth, dash: [m.dashLength]))
                    }
            }
        }
        .overlay(alignment: .top) {
            if dropTargeted {
                shape.stroke(Color.accentColor, lineWidth: m.outlineWidth).aspectRatio(m.previewAspect, contentMode: .fit)
            }
        }
        .onDrop(of: [.image], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(for: .image) { data, _ in
                Task { @MainActor in usePhoto { data } }
            }
            return true
        }
    }

    /// One of Apple's wallpapers. One with a night picture shows it on the right half, as "Day and
    /// night" does.
    private func appleCard(_ wallpaper: MacAppleWallpaper) -> some View {
        let choice = MacWallpaperChoice.apple(id: wallpaper.id)
        return card(name: wallpaper.name, detail: wallpaper.dark == nil ? "From Apple" : "From Apple, day and night",
                    selected: store.choice == choice) {
            store.choose(choice)
        } preview: {
            ZStack {
                if let file = WallpaperStore.appleFile(wallpaper.lightThumb) { WallpaperThumbnail(file: file) }
                if let file = wallpaper.darkThumb.flatMap(WallpaperStore.appleFile) {
                    WallpaperThumbnail(file: file).mask {
                        HStack(spacing: 0) {
                            Color.clear
                            Color.black
                        }
                    }
                }
            }
        }
    }

    /// One choice: a preview (outlined and badged when chosen), its name and a line under it.
    private func card<Preview: View>(name: String, detail: String, selected: Bool, choose: @escaping () -> Void,
                                     @ViewBuilder preview: () -> Preview) -> some View {
        Button {
            failed = false
            choose()
        } label: {
            VStack(alignment: .leading, spacing: m.textSpacing) {
                // The card sets the size: a wide picture is cropped to it, never widens it.
                Color.clear
                    .aspectRatio(m.previewAspect, contentMode: .fit)
                    .overlay { preview() }
                    .clipShape(shape)
                    .overlay(alignment: .topTrailing) { if selected { badge } }
                    .overlay {
                        if selected {
                            shape.inset(by: -(m.outlineGap + m.outlineWidth / 2))
                                .stroke(Color.accentColor, lineWidth: m.outlineWidth)
                        }
                    }
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.system(size: m.nameSize, weight: .semibold))
                    Text(detail).font(.system(size: m.detailSize)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var badge: some View {
        Image(systemName: "checkmark")
            .font(.system(size: m.badgeGlyph, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: m.badgeSize, height: m.badgeSize)
            .background(Color.accentColor, in: Circle())
            .padding(m.badgeInset)
            .accessibilityHidden(true)
    }
}

/// A picture file, read once away from the main thread at the size a card needs.
private struct WallpaperThumbnail: View {
    let file: URL
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image { Image(decorative: image, scale: scale).resizable().scaledToFill() }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .task(id: file) {
                // The card is wider than high and the picture may be square or upright: twice its width
                // covers both.
                let pixels = Int(geometry.size.width * scale * 2)
                guard pixels > 0 else { return }
                image = await Task.detached { [file] in MacWallpaperPicture.read(file, maxPixels: pixels) }.value
            }
        }
    }
}

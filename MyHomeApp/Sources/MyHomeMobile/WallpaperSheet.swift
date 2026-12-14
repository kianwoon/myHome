import PhotosUI
import SwiftUI

/// The Wallpaper sheet (docs/ios27-option-a/WallpaperOptionA.dc.html), opened from the Accounts
/// screen: "Day and night" (the default; its preview shows the day gradient beside the night one) or
/// "Your photo", picked with the system Photos picker (which needs no permission). The chosen one
/// has a white outline and a check badge. The photo is stored by `WallpaperStore`.
struct WallpaperSheet: View {
    @ObservedObject private var store = WallpaperStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picked: PhotosPickerItem?

    private var m: GlowTheme.Metrics.WallpaperSheet { GlowTheme.metrics.wallpaperSheet }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.previewRadius) }

    var body: some View {
        VStack(alignment: .leading, spacing: m.contentSpacing) {
            header
            Text("wallpaper.explanation")
                .font(GlowTheme.font(m.explanationSize, .regular))
                .wallpaperText(m.explanationOpacity)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: m.gridSpacing, alignment: .top), count: m.columns),
                      spacing: m.gridSpacing) {
                dayNightChoice
                photoChoice
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, m.sidePadding)
        .padding(.top, m.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { GlowWallpaper() }
        .fontDesign(GlowTheme.fontDesign)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { store.setPhoto(from: data) }
                picked = nil
            }
        }
    }

    private var header: some View {
        ZStack {
            Text("wallpaper.title")
                .font(GlowTheme.font(m.titleSize, .semibold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            HStack {
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Text("accounts.done")
                        .font(GlowTheme.font(m.doneTextSize, .semibold))
                        .padding(.horizontal, m.donePadding)
                        .frame(height: m.doneHeight)
                }
                .buttonStyle(.glass)
            }
        }
    }

    // MARK: Choices

    private var dayNightChoice: some View {
        Button { store.choose(.dayNight) } label: {
            choice(name: "wallpaper.dayNight", detail: "wallpaper.dayNight.detail", selected: store.choice == .dayNight) {
                HStack(spacing: 0) {
                    WallpaperGradient(scheme: .light)
                    WallpaperGradient(scheme: .dark)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(store.choice == .dayNight ? .isSelected : [])
    }

    private var photoChoice: some View {
        PhotosPicker(selection: $picked, matching: .images) {
            choice(name: "wallpaper.photo", detail: "wallpaper.photo.detail", selected: store.choice == .photo) {
                if let photo = store.photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(store.choice == .photo ? .isSelected : [])
    }

    /// The glass tile with an image icon and a dashed edge, shown until a photo is chosen.
    private var placeholder: some View {
        Image(systemName: "photo")
            .font(.system(size: m.placeholderGlyph, weight: .regular))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glowGlass(in: shape)
            .overlay {
                shape.strokeBorder(Color.glow(.paper).opacity(m.dashOpacity),
                                   style: StrokeStyle(lineWidth: m.dashWidth, dash: [m.dashLength]))
            }
    }

    /// One choice: a preview (clipped to the card shape, outlined and badged when chosen), its name
    /// and a line under it.
    private func choice<Preview: View>(name: LocalizedStringKey, detail: LocalizedStringKey, selected: Bool,
                                       @ViewBuilder preview: () -> Preview) -> some View {
        VStack(alignment: .leading, spacing: m.textSpacing) {
            preview()
                .frame(maxWidth: .infinity)
                .frame(height: m.previewHeight)
                .clipShape(shape)
                .overlay(alignment: .topTrailing) { if selected { badge } }
                .overlay {
                    if selected {
                        shape.inset(by: -(m.outlineGap + m.outlineWidth / 2))
                            .stroke(Color.glow(.paper), lineWidth: m.outlineWidth)
                    }
                }
                .shadow(color: Color.glow(.ink).opacity(m.shadowOpacity), radius: GlowTheme.radius(forBlur: m.shadowBlur),
                        x: 0, y: m.shadowOffsetY)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(GlowTheme.font(m.nameSize, .semibold)).wallpaperText()
                Text(detail).font(GlowTheme.font(m.detailSize, .regular)).wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The accent-coloured check on the chosen preview.
    private var badge: some View {
        Image(systemName: "checkmark")
            .font(.system(size: m.badgeGlyph, weight: .heavy))
            .foregroundStyle(Color.glow(.paper))
            .frame(width: m.badgeSize, height: m.badgeSize)
            .background(GlowTheme.systemColour(named: GlowTheme.metrics.tabBar.accentName) ?? .accentColor, in: Circle())
            .padding(m.badgeInset)
            .accessibilityHidden(true)
    }
}

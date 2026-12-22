import SwiftUI

/// The Option A look for a `Form` or `List` (docs/ios27-option-a): the wallpaper behind it, every row on
/// system glass (see `GlowSection`). The rows and the bar's buttons follow the real appearance: light
/// glass with black words in light mode, dark glass with white words in dark mode, as every other round
/// button in the app. The bar's title sits on the wallpaper, so it is white (`glowTitle`).
private struct GlowForm: ViewModifier {
    func body(content: Content) -> some View { content.glowScreen() }
}

extension View {
    /// Turns a `Form` / `List` (and the screen it fills) into the Option A look; see `GlowForm`.
    func glowForm() -> some View { modifier(GlowForm()) }

    /// The bar title of a screen on the wallpaper: drawn by us in the wallpaper's white, because the
    /// system's own title is black by Day. `navigationTitle` still names the screen for the Back
    /// button and VoiceOver.
    func glowTitle(_ title: Text) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    title.font(.headline).lineLimit(1).wallpaperText().accessibilityAddTraits(.isHeader)
                }
            }
    }

    /// `glowTitle` for a localized title.
    func glowTitle(_ key: LocalizedStringKey) -> some View { glowTitle(Text(key)) }
}

/// A `Section` for a `glowForm()` list: its rows sit on system glass (a list row background is set per
/// section, not on the list) and its header and footer are white words on the wallpaper.
struct GlowSection<Content: View, Header: View, Footer: View>: View {
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        Section {
            content
                .listRowBackground(Rectangle().fill(.clear).glowGlass(in: Rectangle()))
        } header: {
            header.wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
        } footer: {
            footer.wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
        }
    }
}

extension GlowSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension GlowSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

extension GlowSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

/// A text field for a row on glass: its placeholder is drawn readable (`glassPlaceholder`), since the
/// system placeholder colour is too faint on glass. `secure` hides what is typed.
struct GlassTextField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var secure = false

    init(_ title: LocalizedStringKey, text: Binding<String>, secure: Bool = false) {
        self.title = title
        _text = text
        self.secure = secure
    }

    var body: some View {
        Group {
            if secure {
                SecureField(title, text: $text, prompt: Text(verbatim: ""))
            } else {
                TextField(title, text: $text, prompt: Text(verbatim: ""))
            }
        }
        .glassPlaceholder(title, isEmpty: text.isEmpty, opacity: GlowTheme.metrics.controls.placeholderOpacity)
    }
}

extension GlowSection where Header == Text, Footer == EmptyView {
    /// `Section("title") { rows }`: a localized title.
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

import SwiftUI

/// A grid of the icons a scene can take (the theme's `scene.icons`); the chosen one is filled.
/// Tapping one reports it; the scene is saved by the editor.
struct SceneIconPicker: View {
    let selection: String
    let onPick: (String) -> Void

    private var m: GlowTheme.Metrics.Scene { GlowTheme.metrics.scene }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: m.pickerIconSize), spacing: m.spacing)], spacing: m.spacing) {
            ForEach(m.icons, id: \.self) { symbol in
                let chosen = symbol == selection
                Button { onPick(symbol) } label: {
                    Image(systemName: symbol)
                        .font(.system(size: m.pickerGlyphSize, weight: .semibold))
                        .foregroundStyle(Color.glow(chosen ? .onText : .controlGlyph))
                        .frame(width: m.pickerIconSize, height: m.pickerIconSize)
                        .background(Color.glow(chosen ? .onFill : .control), in: Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("scene.icon"))
                .accessibilityValue(Text(symbol))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(.vertical, m.stripTopSpacing)
    }
}

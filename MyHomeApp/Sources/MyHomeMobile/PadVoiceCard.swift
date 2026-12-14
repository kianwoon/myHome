import SwiftUI

/// The iPad Home's voice card (docs/ios27-option-a/iPadHomeOptionA.dc.html): a glass card with a
/// near-white circle holding the mic and "Hold to talk". Tapping it opens the Voice section, where
/// the microphone really is held.
struct PadVoiceCard: View {
    let onOpen: () -> Void

    private var m: GlowTheme.Metrics.Pad.Voice { GlowTheme.metrics.pad.voice }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: m.spacing) {
                Image(systemName: "mic.fill")
                    .font(.system(size: m.glyph))
                    .foregroundStyle(Color.glow(.ink))
                    .frame(width: m.circle, height: m.circle)
                    .background(Color.glow(.paper).opacity(GlowTheme.metrics.tile.onFillOpacity), in: Circle())
                    .accessibilityHidden(true)
                Text("voice.mic")
                    .font(GlowTheme.font(m.titleSize, .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(m.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glowGlass(in: shape, interactive: true)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}

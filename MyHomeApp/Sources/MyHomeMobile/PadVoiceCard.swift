import SwiftUI

/// The iPad Home's voice card (docs/ios27-option-a/iPadHomeOptionA.dc.html): a glass card with a
/// prominent circle holding the mic and "Hold to talk". Holding the mic records and sends the
/// request right here, through the Voice screen's own model (`VoiceModel`, `VoiceMicButton`), and the
/// reply's short spoken text shows under the title; a tap anywhere else on the card opens the Voice
/// section for the whole conversation.
struct PadVoiceCard: View {
    @ObservedObject var model: VoiceModel
    let onOpen: () -> Void

    private var m: GlowTheme.Metrics.Pad.Voice { GlowTheme.metrics.pad.voice }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        HStack(spacing: m.spacing) {
            VoiceMicButton(listener: model.listener, busy: model.busy,
                           onPress: model.pressBegan, onRelease: model.pressEnded,
                           size: m.circle, glyph: m.glyph, onGlass: true)
            VStack(alignment: .leading, spacing: m.textSpacing) {
                Text("voice.mic")
                    .font(GlowTheme.font(m.titleSize, .semibold))
                    .foregroundStyle(.primary)
                if let issue = model.issue {
                    Text(issue.text)
                        .font(GlowTheme.font(m.replySize, .semibold))
                        .foregroundStyle(Color.glow(.dangerText))
                } else if let reply = model.turns.last?.reply {
                    Text(reply)
                        .font(GlowTheme.font(m.replySize, .regular))
                        .foregroundStyle(.glassSubtext)
                        .lineLimit(m.replyLines)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(m.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glowGlass(in: shape, interactive: true)
        .contentShape(shape)
        // The mic's own press gesture wins over this tap; the rest of the card opens the Voice section.
        .onTapGesture(perform: onOpen)
        .accessibilityAction(named: Text("voice.open"), onOpen)
    }
}

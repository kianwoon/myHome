import SwiftUI

/// The Voice tab's microphone (docs/ios27-option-a/VoiceOptionA.dc.html): a prominent round button
/// (`glowProminent`) beside the text field. Hold it to talk: `onPress` when the finger goes down,
/// `onRelease` when it lifts. While the app listens it swells a little and shows a waveform; while a
/// request runs its glyph is dimmed.
struct VoiceMicButton: View {
    @ObservedObject var listener: SpeechListener
    let busy: Bool
    let onPress: () -> Void
    let onRelease: () -> Void
    /// Overrides of the Voice tab's circle and glyph sizes (the iPad card's own mic); nil keeps them.
    var size: Double? = nil
    var glyph: Double? = nil
    /// True on a glass card (the iPad's), false straight on the wallpaper.
    var onGlass = false
    @State private var holding = false

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }
    private var listening: Bool { listener.isListening }

    var body: some View {
        Image(systemName: listening ? "waveform" : "mic.fill")
            .font(GlowTheme.font(glyph ?? m.micGlyph))
            .opacity(busy ? GlowTheme.metrics.controls.disabledOpacity : 1)
            .glowSquare(size ?? m.micSize)
            .glowProminent(in: Circle(), onGlass: onGlass)
            .scaleEffect(listening ? m.listeningScale : 1)
            .stateMotion(value: listening)
            // The press lives on this view, which stays put while the glyph changes: a gesture on a
            // view that is rebuilt when listening starts would end.
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !holding else { return }
                    holding = true
                    onPress()
                }
                .onEnded { _ in
                    holding = false
                    onRelease()
                })
            .accessibilityElement()
            .accessibilityLabel("voice.mic")
            .accessibilityAddTraits(.isButton)
    }
}

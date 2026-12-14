import SwiftUI

/// The Voice tab's orb (docs/glow-mockup/Voice.dc.html): a pale sphere with a mic on it, a soft
/// breathing glow behind it, and its caption. Hold it to talk.
///
/// It moves only while the app really is listening (`SpeechListener.isListening`: ripples, a
/// faster glow and moving bars) or speaking (`SpeechSpeaker.isSpeaking`: a slow glow). At rest it
/// is still, and with Reduce Motion it stays still in every state.
struct VoiceOrb: View {
    @ObservedObject var listener: SpeechListener
    @ObservedObject var speaker: SpeechSpeaker
    let busy: Bool
    let onPress: () -> Void
    let onRelease: () -> Void
    @State private var holding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }
    private var listening: Bool { listener.isListening }
    private var speaking: Bool { speaker.isSpeaking }
    private var moving: Bool { (listening || speaking) && !reduceMotion }

    var body: some View {
        VStack(spacing: m.orbSpacing) {
            Group {
                if moving {
                    TimelineView(.animation) { clock in
                        layers(time: clock.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    layers(time: nil)
                }
            }
            .frame(width: m.orbFrame, height: m.orbFrame)
            // The press lives here, on a view that stays put: the layers inside are rebuilt when
            // listening starts (the animation clock switches on), which would end a gesture on them.
            .contentShape(Circle().inset(by: (m.orbFrame - m.orbSize) / 2))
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
            caption
        }
    }

    private var caption: some View {
        Text(listening ? "voice.listening" : speaking ? "voice.speaking" : "voice.mic")
            .font(GlowTheme.font(m.labelSize, .heavy))
            .foregroundStyle(Color.glow(.text))
            .accessibilityHidden(true)
    }

    // MARK: Layers

    /// The glow, the ripples, and the sphere. `time` is nil while nothing moves.
    private func layers(time: Double?) -> some View {
        ZStack {
            glow(time: time)
            if let time, listening {
                ripple(time: time, delay: 0)
                ripple(time: time, delay: m.rippleDelay)
            }
            sphere(time: time)
        }
    }

    /// The breathing glow: it swells and brightens once per period, fast while listening, slow while speaking.
    private func glow(time: Double?) -> some View {
        let period = listening ? m.breatheListeningSeconds : m.breatheSpeakingSeconds
        let swell = time.map { wave($0, period: period) } ?? 0
        let half = m.orbFrame / 2
        return Circle()
            .fill(RadialGradient(colors: [Color.glow(.paper).opacity(m.glowStartOpacity), Color.glow(.paper).opacity(0)],
                                 center: .center, startRadius: 0, endRadius: half * m.glowEnd))
            .scaleEffect(1 + (m.breatheScale - 1) * swell)
            .opacity(m.breatheMinOpacity + (m.breatheMaxOpacity - m.breatheMinOpacity) * swell)
            .accessibilityHidden(true)
    }

    private func ripple(time: Double, delay: Double) -> some View {
        let progress = cycle(time - delay, period: m.rippleSeconds)
        let eased = 1 - (1 - progress) * (1 - progress)
        return Circle()
            .strokeBorder(Color.glow(.text), lineWidth: m.rippleWidth)
            .padding(m.rippleInset)
            .scaleEffect(m.rippleFromScale + (m.rippleToScale - m.rippleFromScale) * eased)
            .opacity(m.rippleOpacity * (1 - eased))
            .accessibilityHidden(true)
    }

    private func sphere(time: Double?) -> some View {
        let size = m.orbSize
        return Circle()
            .fill(sphereGradient)
            .frame(width: size, height: size)
            .background { shadow }
            .overlay { glyph(time: time) }
            .scaleEffect(listening ? m.listeningScale : 1)
            .stateMotion(value: listening)
            .opacity(busy ? GlowTheme.metrics.controls.disabledOpacity : 1)
    }

    /// A radial gradient from a highlight at the sphere's upper left to its far edge, as the mockup's
    /// `radial-gradient(circle at 35% 30%)`, whose radius runs to the farthest corner.
    private var sphereGradient: RadialGradient { Self.sphereGradient(size: m.orbSize) }

    /// The sphere's gradient for an orb of `size` points; the iPad Home's voice card draws a small one.
    static func sphereGradient(size: Double) -> RadialGradient {
        let m = GlowTheme.metrics.voice
        let far = hypot(max(m.sphereCenterX, 1 - m.sphereCenterX), max(m.sphereCenterY, 1 - m.sphereCenterY))
        return RadialGradient(
            stops: [.init(color: .glow(.paper), location: 0),
                    .init(color: .glow(.orbMid), location: m.sphereMid),
                    .init(color: .glow(.orbEdge), location: 1)],
            center: UnitPoint(x: m.sphereCenterX, y: m.sphereCenterY),
            startRadius: 0, endRadius: far * size)
    }

    /// The soft white light under the sphere (a CSS shadow with a negative spread).
    private var shadow: some View {
        Circle()
            .fill(Color.glow(.paper).opacity(m.shadowOpacity))
            .padding(-m.shadowSpread)
            .blur(radius: GlowTheme.radius(forBlur: m.shadowBlur))
            .offset(y: m.shadowOffsetY)
            .accessibilityHidden(true)
    }

    /// The mic at rest, five bars while listening (still when Reduce Motion is on).
    @ViewBuilder private func glyph(time: Double?) -> some View {
        if listening {
            HStack(spacing: m.barSpacing) {
                ForEach(0..<m.barCount, id: \.self) { index in
                    let swell = time.map { wave($0, period: m.barSeconds, delay: Double(index) * m.barDelay) } ?? 1
                    RoundedRectangle(cornerRadius: m.barRadius)
                        .fill(Color.glow(.onText))
                        .frame(width: m.barWidth, height: m.barHeight)
                        .scaleEffect(y: m.barMinScale + (1 - m.barMinScale) * swell)
                }
            }
            .accessibilityHidden(true)
        } else {
            Image(systemName: "mic")
                .font(.system(size: m.micGlyph, weight: .semibold))
                .foregroundStyle(Color.glow(.onText))
                .accessibilityHidden(true)
        }
    }

    // MARK: Time

    /// Where `time` is in a repeating period, 0..<1, after `delay` seconds.
    private func cycle(_ time: Double, period: Double) -> Double {
        guard period > 0 else { return 0 }
        let phase = (time / period).truncatingRemainder(dividingBy: 1)
        return phase < 0 ? phase + 1 : phase
    }

    /// An ease-in-out swell: 0 at the start of the period, 1 at its middle, 0 at its end.
    private func wave(_ time: Double, period: Double, delay: Double = 0) -> Double {
        0.5 - 0.5 * cos(2 * .pi * cycle(time - delay, period: period))
    }
}

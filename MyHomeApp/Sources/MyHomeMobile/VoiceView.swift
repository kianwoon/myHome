import SwiftUI

/// The Voice tab (Glow, docs/glow-mockup/Voice.dc.html): hold the orb to talk (or type), the agent
/// answers on screen and aloud. Needs the voice settings from the plist, which a signed-in app has.
struct VoiceView: View {
    let services: HomeServices

    var body: some View {
        if let voice = services.voice, let models = services.models {
            VoiceScreen(services: services, voice: voice, models: models)
        } else {
            ContentUnavailableView("voice.unavailable", systemImage: "mic.slash")
        }
    }
}

private struct VoiceScreen: View {
    @StateObject private var model: VoiceModel
    @ObservedObject var models: ModelSettingsStore
    @State private var typed = ""
    @State private var showSettings = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var controls: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }
    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    init(services: HomeServices, voice: VoiceConfig, models: ModelSettingsStore) {
        _model = StateObject(wrappedValue: VoiceModel(services: services, voice: voice))
        self.models = models
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            transcript.padding(.top, m.transcriptTopSpacing)
            if let issue = model.issue {
                IssueBanner(issue: issue, onModelSettings: { showSettings = true })
                    .padding(.top, m.bubbleSpacing)
            }
            VoiceOrb(listener: model.listener, speaker: model.speaker, busy: model.busy,
                     onPress: model.pressBegan, onRelease: model.pressEnded)
                .padding(.top, m.orbTopSpacing)
            composer.padding(.top, m.orbBottomSpacing)
        }
        .padding(.horizontal, screen.sidePadding)
        .padding(.top, screen.headerTopPadding)
        .padding(.bottom, screen.contentSpacing)
        .fontDesign(GlowTheme.fontDesign)
        .sheet(isPresented: $showSettings) { ModelSettingsView(store: models, standalone: true) }
    }

    private var header: some View {
        HStack {
            GlowTitle(key: "voice.title")
            Spacer(minLength: 0)
            HStack(spacing: controls.buttonSpacing) {
                GlowRoundButton(symbol: "trash", label: "voice.clear", glass: true) { model.clear() }
                    .disabled(model.turns.isEmpty)
                    .opacity(model.turns.isEmpty ? controls.disabledOpacity : 1)
                GlowRoundButton(symbol: "slider.horizontal.3", label: "voice.settings", glass: true) { showSettings = true }
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: m.bubbleSpacing) {
                    if model.turns.isEmpty {
                        Text("voice.hint")
                            .font(GlowTheme.font(m.hintSize, .regular))
                            .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.top, m.hintTopPadding)
                    }
                    ForEach(model.turns) { VoiceTurnView(turn: $0).id($0.id) }
                    LiveTranscript(listener: model.listener)
                    if model.busy { ProgressView().tint(Color.glow(.paper)).frame(maxWidth: .infinity) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.turns.count) { _, _ in
                if let last = model.turns.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    private var canSend: Bool { !typed.trimmed.isEmpty && !model.busy }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: m.composerSpacing) {
            TextField("voice.placeholder", text: $typed,
                      prompt: Text("voice.placeholder").foregroundStyle(Color.glow(.paper).opacity(GlowTheme.metrics.glass.subtextOpacity)),
                      axis: .vertical)
                .lineLimit(1...m.composerMaxLines)
                .font(GlowTheme.font(controls.searchTextSize, .regular))
                .foregroundStyle(Color.glow(.paper))
                .tint(Color.glow(.paper))
                .submitLabel(.send)
                .onSubmit(sendTyped)
                .padding(.horizontal, m.composerPadding)
                .padding(.vertical, m.composerVerticalPadding)
                .frame(minHeight: m.composerHeight)
                .glowGlass(in: RoundedRectangle(cornerRadius: m.composerRadius))
            Button(action: sendTyped) {
                Image(systemName: "arrow.up")
                    .font(.system(size: m.sendGlyph, weight: .bold))
                    .foregroundStyle(Color.glow(.paper))
                    .frame(width: m.composerHeight, height: m.composerHeight)
                    .glowGlass(in: Circle(), interactive: true)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .opacity(canSend ? 1 : controls.disabledOpacity)
            .accessibilityLabel("voice.send")
        }
    }

    private func sendTyped() {
        let text = typed
        typed = ""
        Task { await model.send(text) }
    }
}

import SwiftUI

/// The Voice tab (docs/ios27-option-a/VoiceOptionA.dc.html): hold the mic (or type) and the agent
/// answers on screen and aloud. What you said is a glass bubble on the right, the answer plain text
/// on the left, with the tile of any device it changed under it. Needs the voice settings from the
/// plist, which a signed-in app has.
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
    @ObservedObject var context: HomeContext
    /// The look of a tile, from the signed-in settings; nil shows no tiles under replies.
    private let layout: HomeLayout?
    @State private var typed = ""
    @State private var showSettings = false

    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }
    private var controls: GlowTheme.Metrics.Controls { GlowTheme.metrics.controls }
    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    init(services: HomeServices, voice: VoiceConfig, models: ModelSettingsStore) {
        _model = StateObject(wrappedValue: VoiceModel(services: services, voice: voice))
        self.models = models
        context = services.context
        layout = services.session.settings?.home
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            transcript.padding(.top, m.transcriptTopSpacing)
            if let issue = model.issue {
                IssueBanner(issue: issue, onModelSettings: { showSettings = true })
                    .padding(.top, m.bubbleSpacing)
            }
        }
        .padding(.horizontal, screen.sidePadding)
        .padding(.top, GlowTheme.metrics.phone.capsuleTopPadding)
        // The composer rides above the tab bar and the keyboard.
        .safeAreaInset(edge: .bottom) {
            composer
                .padding(.horizontal, screen.sidePadding)
                .padding(.bottom, m.composerBottomPadding)
        }
        .fontDesign(GlowTheme.fontDesign)
        .sheet(isPresented: $showSettings) { ModelSettingsView(store: models, standalone: true) }
    }

    /// The glass buttons at the top right, then the large title.
    private var header: some View {
        VStack(alignment: .leading, spacing: controls.titleSpacing) {
            HStack(spacing: controls.buttonSpacing) {
                Spacer(minLength: 0)
                GlowRoundButton(symbol: "trash", label: "voice.clear", glass: true) { model.clear() }
                    .disabled(model.turns.isEmpty)
                    .opacity(model.turns.isEmpty ? controls.disabledOpacity : 1)
                GlowRoundButton(symbol: "slider.horizontal.3", label: "voice.settings", glass: true) { showSettings = true }
            }
            GlowTitle(key: "voice.title").padding(.top, -controls.titleOverlap)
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
                    ForEach(model.turns) { VoiceTurnView(turn: $0, context: context, layout: layout).id($0.id) }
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

    /// The glass "Type a request" field and, beside it, the mic (hold to talk); once something is
    /// typed the mic's place takes the send button.
    private var composer: some View {
        HStack(alignment: .bottom, spacing: m.composerSpacing) {
            TextField("voice.placeholder", text: $typed,
                      prompt: Text(verbatim: ""),
                      axis: .vertical)
                .glassPlaceholder("voice.placeholder", isEmpty: typed.isEmpty,
                                  opacity: controls.placeholderOpacity)
                .lineLimit(1...m.composerMaxLines)
                .font(GlowTheme.font(controls.searchTextSize, .regular))
                .foregroundStyle(.primary)
                .submitLabel(.send)
                .onSubmit(sendTyped)
                .padding(.horizontal, m.composerPadding)
                .padding(.vertical, m.composerVerticalPadding)
                .frame(minHeight: m.composerHeight)
                .glowGlass(in: RoundedRectangle(cornerRadius: m.composerRadius))
            if typed.trimmed.isEmpty {
                VoiceMicButton(listener: model.listener, busy: model.busy,
                               onPress: model.pressBegan, onRelease: model.pressEnded)
            } else {
                sendButton
            }
        }
    }

    private var sendButton: some View {
        Button(action: sendTyped) {
            Image(systemName: "arrow.up")
                .font(.system(size: m.sendGlyph, weight: .bold))
                .foregroundStyle(Color.glow(.ink))
                .frame(width: m.micSize, height: m.micSize)
                .background(Color.glow(.paper).opacity(GlowTheme.metrics.tile.onFillOpacity), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .opacity(canSend ? 1 : controls.disabledOpacity)
        .accessibilityLabel("voice.send")
    }

    private func sendTyped() {
        let text = typed
        typed = ""
        Task { await model.send(text) }
    }
}

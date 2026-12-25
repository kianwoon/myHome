import BriturnCloud
import HomeReach
import SwiftUI

/// What a light page controls: one group or one light, by id so the page keeps
/// following the model as readings arrive.
enum BriturnTarget: Hashable, Identifiable {
    case group(String)
    case row(String)

    var id: Self { self }
}

/// Full-screen controls for one light or group (Glow, docs/glow-mockup/Light.dc.html): a header
/// with back and power, the level and the colour's name, a big lamp (a tap switches the light), a
/// brightness slider and a row of white and colour presets, over a halo in the light's colour. As the
/// lights support, a "Fine tune" fold keeps the continuous white-temperature slider and colour wheel.
/// Nothing is confirmed with a button: every control sends when the finger lifts, after a short
/// debounce, and the page ignores reported state while a touch or a send is pending (and for the
/// readback lag after).
struct BriturnLightPage: View {
    @ObservedObject var model: BriturnModel
    let target: BriturnTarget
    /// True inside an item's control card: only the brightness and tone controls are drawn.
    var embedded = false
    @Environment(\.dismiss) private var dismiss

    enum Mode: Hashable { case white, colour }

    @State private var brightness = LitBrightness.sliderRange.lowerBound
    /// False until the light reports a level or the user sets one: a dash is shown, not a number.
    @State private var levelKnown = false
    @State private var cct = BriturnLightPage.cctMidpoint
    @State private var hue = 0.0
    @State private var saturation = 0.0
    @State private var mode: Mode = .white
    @State private var seeded = false
    @State private var fineOpen = false
    /// A finger is on a control.
    @State private var touching = false
    /// The debounced send, and whether it must carry the white/colour (not just the level).
    @State private var pending: Task<Void, Never>?
    @State private var pendingTone = false
    @State private var holdUntil = Date.distantPast

    private static let cctSpan = Double(BriturnControlRange.cct.lowerBound)...Double(BriturnControlRange.cct.upperBound)
    private static let cctMidpoint = (cctSpan.lowerBound + cctSpan.upperBound) / 2

    private var m: GlowTheme.Metrics.Light { GlowTheme.metrics.light }
    private var screen: GlowTheme.Metrics.Screen { GlowTheme.metrics.screen }

    var body: some View {
        Group {
            if embedded { embeddedControls } else { page }
        }
        .onAppear(perform: seed)
        .onChange(of: subject?.state) { _, _ in
            if !touching && pending == nil && Date() >= holdUntil { seed() }
        }
        .onDisappear { pending?.cancel() }
    }

    private var page: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                if let subject = subject {
                    content(subject)
                }
            }
            .padding(.horizontal, screen.sidePadding)
            .frame(maxWidth: m.columnWidth)
            .padding(.top, screen.headerTopPadding)
            .padding(.bottom, screen.sectionSpacing)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(alignment: .top) { halo }
        .background { Color.glow(.background).ignoresSafeArea() }
        .presentationBackground(Color.glow(.background))
        // A fixed dark page (the lamp is lit against it): dark scheme in both appearances, so the
        // system controls on it (sliders, links) never turn dark-on-dark.
        .environment(\.colorScheme, .dark)
        .fontDesign(GlowTheme.fontDesign)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            GlowRoundButton(symbol: "chevron.left", label: "accounts.done", glyph: .controlGlyph,
                            glyphSize: m.backGlyph, fillOpacity: m.backFillOpacity) { dismiss() }
            Spacer(minLength: 0)
            Text(subject?.title ?? "")
                .font(GlowTheme.font(m.titleSize, .heavy))
                .foregroundStyle(Color.glow(.text))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let subject = subject { powerButton(subject) } else { Color.clear.frame(width: GlowTheme.metrics.controls.roundSize) }
        }
    }

    private func powerButton(_ subject: Subject) -> some View {
        let size = GlowTheme.metrics.controls.roundSize
        let on = subject.isOn
        return Button { switchPower(subject) } label: {
            Image(systemName: "power")
                .font(GlowTheme.font(m.backGlyph, .heavy))
                .foregroundStyle(Color.glow(on ? .litInk : .textMuted))
                .glowSquare(size)
                .background(on ? tint(subject) : Color.glow(.raised), in: Circle())
                .overlay {
                    if !on {
                        Circle().strokeBorder(Color.glow(.raisedBorder), lineWidth: GlowTheme.metrics.controls.roundBorder)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!subject.canPower || model.powerBlocked)
        .stateMotion(value: on)
        .stateMotion(value: tint(subject))
        .accessibilityLabel("briturn.control.power")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Content

    private func content(_ subject: Subject) -> some View {
        // Not gated on a send in flight: the model queues the newest change.
        let enabled = subject.isLit
        let dimmed = model.layout?.briturnDisabledOpacity ?? 1
        return VStack(spacing: 0) {
            statusBlock(subject)
            levelBlock(subject)
                .padding(.top, m.levelTopSpacing)
            LightLamp(tint: tint(subject), isOn: subject.isOn, level: brightness) {
                guard subject.canPower, !model.powerBlocked else { return }
                switchPower(subject)
            }
            .padding(.top, m.lampTopSpacing)
            .accessibilityLabel("briturn.control.power")
            .accessibilityValue(Text(levelText(subject)))
            if subject.supportsBrightness, let layout = model.layout {
                sliderAndTone(subject, layout)
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : dimmed)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The brightness slider and the tone controls under it: shared by the page and by the control
    /// card (`embedded`), so a level or colour change is sent by the one set of seed, debounce and
    /// dispatch code.
    @ViewBuilder private func sliderAndTone(_ subject: Subject, _ layout: HomeLayout) -> some View {
        GlowSlider(value: Binding(get: { brightness }, set: { brightness = $0; levelKnown = true }),
                   range: LitBrightness.sliderRange,
                   label: "briturn.control.brightness", step: layout.briturnHapticStepPercent,
                   onBegin: begin, onEnd: { release(tone: false) })
            .frame(width: embedded ? nil : m.sliderWidth)
            .padding(.top, embedded ? 0 : m.sliderTopSpacing)
        tone(subject, layout)
    }

    /// The card's compact form: the same slider and tone controls, without the header, lamp and halo.
    /// On the page's own dark ground (the card gives it), so the controls keep their dark-page inks.
    @ViewBuilder private var embeddedControls: some View {
        if let subject = subject, let layout = model.layout {
            let enabled = subject.isLit
            VStack(spacing: 0) {
                if subject.supportsBrightness { sliderAndTone(subject, layout) } else { tone(subject, layout) }
            }
            .disabled(!enabled)
            .opacity(enabled ? 1 : (layout.briturnDisabledOpacity))
            .environment(\.colorScheme, .dark)
            .fontDesign(GlowTheme.fontDesign)
        }
    }

    /// The full status of a group ("0 of 2 on, 1 offline") and, for lights that cannot be reached,
    /// when each was last seen and what to check.
    @ViewBuilder private func statusBlock(_ subject: Subject) -> some View {
        if subject.detail != nil || !subject.unreachable.isEmpty {
            VStack(spacing: m.fineSpacing) {
                if let detail = subject.detail {
                    Text(detail)
                        .font(GlowTheme.font(m.swatchTitleSize, .semibold))
                        .foregroundStyle(Color.glow(.textMuted))
                }
                BriturnOfflineNote(model: model, rows: subject.unreachable, centered: true)
            }
            .padding(.top, m.levelTopSpacing)
        }
    }

    /// The level ("70%" or "Off") over the colour's name, or what to do to switch the light on.
    private func levelBlock(_ subject: Subject) -> some View {
        VStack(spacing: 0) {
            Text(levelText(subject))
                .font(GlowTheme.font(m.levelSize, .heavy))
                .tracking(m.levelSize * m.levelTracking)
                .foregroundStyle(Color.glow(.text))
                .minimumScaleFactor(m.levelMinScale)
                .lineLimit(1)
            Text(subject.isOn ? (colourName(subject) ?? " ") : String(localized: "light.hint.off"))
                .font(GlowTheme.font(m.nameSize, .bold))
                .foregroundStyle(Color.glow(.textMuted))
                .multilineTextAlignment(.center)
        }
        .stateMotion(value: subject.isOn)
    }

    private func levelText(_ subject: Subject) -> String {
        guard subject.isOn else { return String(localized: "light.off") }
        return levelKnown ? level.formatted(.percent.precision(.fractionLength(0))) : String(localized: "tile.levelUnknown")
    }

    /// A colour or white carries a level with it: full, while the light's own is unknown.
    private func settleLevel() {
        guard !levelKnown else { return }
        brightness = LitBrightness.sliderRange.upperBound
        levelKnown = true
    }

    /// The white presets and colour presets the light supports, and (folded) the continuous controls.
    @ViewBuilder private func tone(_ subject: Subject, _ layout: HomeLayout) -> some View {
        let active = activeMode(subject)
        let swatches = LightSwatch.presets(white: subject.supportsWhite, colour: subject.supportsColour)
        if !swatches.isEmpty {
            LightSwatchRow(swatches: swatches, isChosen: { swatch in
                subject.isOn && swatch.matches(white: active == .white, cct: cct, hue: hue, saturation: saturation)
            }, pick: pick)
            .padding(.top, m.swatchTopSpacing)
        }
        if subject.supportsWhite || subject.supportsColour {
            fineTune(subject, layout, active: active)
                .padding(.top, m.fineTopSpacing)
        }
    }

    /// The continuous controls: a fold that opens the white-temperature slider or the colour wheel.
    private func fineTune(_ subject: Subject, _ layout: HomeLayout, active: Mode) -> some View {
        VStack(spacing: m.fineSpacing) {
            Button { withAnimation { fineOpen.toggle() } } label: {
                HStack(spacing: m.fineSpacing / 2) {
                    Text("light.fineTune").font(GlowTheme.font(m.swatchTitleSize, .heavy))
                    Image(systemName: "chevron.down")
                        .font(GlowTheme.font(m.fineGlyph, .heavy))
                        .rotationEffect(.degrees(fineOpen ? m.fineOpenDegrees : 0))
                }
                .foregroundStyle(Color.glow(.textSecondary))
                .frame(maxWidth: .infinity)
                .glowMinHeight(GlowTheme.metrics.controls.segmentHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            if fineOpen {
                if subject.supportsWhite && subject.supportsColour {
                    GlowSegmented(options: [Mode.white, Mode.colour], selection: modeBinding,
                                  title: { $0 == .white ? "briturn.control.white" : "briturn.control.colour" },
                                  label: "briturn.control.temperature")
                }
                if active == .white && subject.supportsWhite {
                    HStack(spacing: m.fineSpacing) {
                        fineLabel("briturn.control.warm")
                        GlowSlider(value: $cct, range: Self.cctSpan, label: "briturn.control.temperature",
                                   step: layout.briturnHapticStepPercent,
                                   onBegin: begin, onEnd: { release(tone: true) })
                        fineLabel("briturn.control.cool")
                    }
                }
                if active == .colour && subject.supportsColour {
                    BriturnColourWheel(hue: $hue, saturation: $saturation,
                                       knobSize: layout.briturnKnobSize, hueSteps: layout.briturnHueSteps,
                                       onBegin: begin, onEnd: { release(tone: true) })
                        .frame(maxWidth: layout.briturnWheelSize, maxHeight: layout.briturnWheelSize)
                }
            }
        }
    }

    private func fineLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(GlowTheme.font(GlowTheme.metrics.tile.stateSize, .semibold))
            .foregroundStyle(Color.glow(.textMuted))
    }

    // MARK: - Colour

    /// The colour the lit light shows: what the controls are set to (so a pick shows at once), else
    /// what the light reports, else the neutral on colour.
    private func tint(_ subject: Subject) -> Color {
        controlsRGB(subject)?.swiftUI ?? subject.lightColour ?? Color.glow(.onFill)
    }

    /// The colour the white or colour controls are set to; nil for a light with neither.
    private func controlsRGB(_ subject: Subject) -> BriturnRGB? {
        guard subject.supportsWhite || subject.supportsColour else { return nil }
        if activeMode(subject) == .colour {
            return BriturnRGB(bytes: BriturnColour.rgb(hue: hue, saturation: saturation))
        }
        return LightTint.endpoints.map { BriturnRGB.white(cct: Int(cct.rounded()), warm: $0.warm, cool: $0.cool) }
    }

    /// "Warm white" ... "Cool white" or "Red" ... "Pink"; nil for a light with no colour control.
    private func colourName(_ subject: Subject) -> String? {
        guard let rgb = controlsRGB(subject) else { return nil }
        if activeMode(subject) == .colour {
            // A chosen preset goes by its own name ("Rose"), any other colour by its hue's.
            let presets = LightSwatch.presets(white: false, colour: subject.supportsColour)
            if let hit = presets.first(where: { $0.matches(white: false, cct: cct, hue: hue, saturation: saturation) }) {
                return hit.name
            }
            return GlowTheme.hueName(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return GlowTheme.whiteName(coolShare: cct / Double(BriturnControlRange.cct.upperBound))
    }

    /// The glow behind the page: a large blurred disc in the light's colour, brighter with the level.
    private var halo: some View {
        let subject = subject
        let on = subject?.isOn == true
        let top = Double(BriturnControlRange.percent.upperBound)
        return Circle()
            .fill(subject.map(tint) ?? Color.glow(.onFill))
            .frame(width: m.haloSize, height: m.haloSize)
            .blur(radius: m.haloBlur)
            .opacity(on ? m.haloBaseOpacity + brightness / top * m.haloLevelOpacity : 0)
            .padding(.top, m.haloTop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .stateMotion(value: on)
    }

    // MARK: - Values

    private var level: Double { Double(Int(brightness.rounded())) / Double(BriturnControlRange.percent.upperBound) }
    private var levelPercent: Int { Int(brightness.rounded()) }
    private var whiteChange: BriturnAdjustment { .white(cct: Int(cct.rounded()), brightness: levelPercent) }
    private var colourChange: BriturnAdjustment {
        .colour(BriturnColour.rgb(hue: hue, saturation: saturation), brightness: levelPercent)
    }

    /// The mode shown: the only one the lights support, else the user's pick.
    private func activeMode(_ subject: Subject) -> Mode {
        if subject.supportsColour && !subject.supportsWhite { return .colour }
        if subject.supportsWhite && !subject.supportsColour { return .white }
        return mode
    }

    private var modeBinding: Binding<Mode> {
        Binding(get: { mode }, set: { newMode in
            mode = newMode
            pending?.cancel()
            pending = nil
            pendingTone = false
            settleLevel()
            dispatch(newMode == .white ? whiteChange : colourChange)
        })
    }

    /// A preset was tapped: set the controls to it and send it at once.
    private func pick(_ swatch: LightSwatch) {
        pending?.cancel()
        pending = nil
        pendingTone = false
        settleLevel()
        switch swatch.kind {
        case .white(let temperature):
            cct = Double(temperature)
            mode = .white
            dispatch(whiteChange)
        case .colour(let presetHue, let presetSaturation):
            hue = presetHue
            saturation = presetSaturation
            mode = .colour
            dispatch(colourChange)
        }
    }

    // MARK: - Sending

    /// A level or colour still waiting to be sent is dropped: it would go out after the power
    /// command, and could light the lamp again.
    private func switchPower(_ subject: Subject) {
        pending?.cancel()
        pending = nil
        pendingTone = false
        Task { await subject.power(!subject.isOn) }
    }

    /// A touch started: stop mirroring state and drop a send that was waiting.
    private func begin() {
        touching = true
        pending?.cancel()
        pending = nil
    }

    /// The finger lifted: send after the debounce. A tone release carries the
    /// brightness with it; a level release alone sends only the level, unless a
    /// tone release is still waiting in the same debounce window.
    private func release(tone: Bool) {
        touching = false
        pendingTone = pendingTone || tone
        let delay = model.layout?.briturnSendDebounceSeconds ?? 0
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * Double(NSEC_PER_SEC)))
            guard !Task.isCancelled else { return }
            let withTone = pendingTone
            pendingTone = false
            pending = nil
            if withTone, let subject = subject {
                settleLevel()
                dispatch(activeMode(subject) == .white ? whiteChange : colourChange)
            } else {
                dispatch(.brightness(levelPercent))
            }
        }
    }

    /// Sends, holds off readback reseeding for the lag window, and on failure
    /// puts the controls back to what the light reports.
    private func dispatch(_ change: BriturnAdjustment) {
        guard let subject = subject else { return }
        holdUntil = Date().addingTimeInterval(model.readbackHoldOff)
        Task {
            if await !subject.send(change) {
                holdUntil = .distantPast
                // What was set did not arrive, and the light never said its level.
                if self.subject?.state?.brightnessPercent == nil { levelKnown = false }
                seed()
            }
        }
    }

    /// Mirrors the light's reported state into the controls.
    private func seed() {
        guard let state = subject?.state else { return }
        if let reported = state.brightnessPercent { brightness = Double(reported); levelKnown = true }
        if let reported = state.cctPercent { cct = Double(reported) }
        if state.hasColour {
            let picked = BriturnColour.hueSaturation(red: state.r, green: state.g, blue: state.b)
            hue = picked.hue
            saturation = picked.saturation
        }
        if !seeded || state.on { mode = state.hasColour ? .colour : .white }
        seeded = true
    }
}

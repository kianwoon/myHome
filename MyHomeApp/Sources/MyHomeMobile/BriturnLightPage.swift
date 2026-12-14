import BriturnCloud
import SwiftUI

/// What a light page controls: one group or one light, by id so the page keeps
/// following the model as readings arrive.
enum BriturnTarget: Hashable, Identifiable {
    case group(String)
    case row(String)

    var id: Self { self }
}

/// Full-screen, non-scrolling controls for one light or group: power, a
/// vertical brightness bar, and (as the lights support) white temperature and
/// colour. Nothing is confirmed with a button: every control sends when the
/// finger lifts, after a short debounce, and the page ignores reported state
/// while a touch or a send is pending (and for the readback lag after).
struct BriturnLightPage: View {
    @ObservedObject var model: BriturnModel
    let target: BriturnTarget
    @Environment(\.dismiss) private var dismiss

    private enum Mode: Hashable { case white, colour }

    @State private var brightness = Double(BriturnControlRange.percent.upperBound)
    @State private var cct = BriturnLightPage.cctMidpoint
    @State private var hue = 0.0
    @State private var saturation = 0.0
    @State private var mode: Mode = .white
    @State private var seeded = false
    /// A finger is on a control.
    @State private var touching = false
    /// The debounced send, and whether it must carry the white/colour (not just the level).
    @State private var pending: Task<Void, Never>?
    @State private var pendingTone = false
    @State private var holdUntil = Date.distantPast

    private static let cctSpan = Double(BriturnControlRange.cct.lowerBound)...Double(BriturnControlRange.cct.upperBound)
    private static let cctMidpoint = (cctSpan.lowerBound + cctSpan.upperBound) / 2

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let subject = subject {
                    content(subject)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(subject?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") { dismiss() }
                }
            }
        }
        .onAppear(perform: seed)
        .onChange(of: subject?.state) { _, _ in
            if !touching && pending == nil && Date() >= holdUntil { seed() }
        }
        .onDisappear { pending?.cancel() }
    }

    private func content(_ subject: Subject) -> some View {
        // Not gated on a send in flight: the model queues the newest change.
        let enabled = subject.isLit
        let dimmed = model.layout?.briturnDisabledOpacity ?? 1
        return VStack(spacing: 16) {
            powerButton(subject)
            if subject.supportsBrightness, let layout = model.layout {
                Group {
                    BriturnBrightnessBar(level: $brightness, width: layout.briturnBarWidth,
                                         height: layout.briturnBarHeight,
                                         cornerRadius: layout.briturnBarCornerRadius,
                                         hapticStep: layout.briturnHapticStepPercent,
                                         onBegin: begin, onEnd: { release(tone: false) },
                                         onCancel: { touching = false })
                    tone(subject, layout)
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : dimmed)
            }
        }
    }

    private func powerButton(_ subject: Subject) -> some View {
        Button {
            Task { await subject.power(!subject.isOn) }
        } label: {
            Image(systemName: "power")
                .font(.largeTitle)
                .foregroundStyle(subject.isOn ? subject.lightColour.map(LightTint.foreground(on:)) ?? OnLook.foreground : .white)
                .frame(maxWidth: .infinity, minHeight: model.layout?.briturnBarWidth ?? 0)
        }
        .buttonStyle(.borderedProminent)
        .tint(subject.isOn ? subject.lightColour ?? .primary : .gray)
        .disabled(!subject.canPower || model.busyID != nil)
        .accessibilityLabel("briturn.control.power")
    }

    @ViewBuilder private func tone(_ subject: Subject, _ layout: HomeLayout) -> some View {
        let active = activeMode(subject)
        if subject.supportsWhite && subject.supportsColour {
            Picker(subject.title, selection: modeBinding) {
                Text("briturn.control.white").tag(Mode.white)
                Text("briturn.control.colour").tag(Mode.colour)
            }
            .pickerStyle(.segmented)
        }
        if active == .white && subject.supportsWhite {
            HStack {
                Text("briturn.control.warm").font(.caption2)
                Slider(value: $cct, in: Self.cctSpan, onEditingChanged: { began in
                    if began { begin() } else { release(tone: true) }
                })
                Text("briturn.control.cool").font(.caption2)
            }
        }
        if active == .colour && subject.supportsColour {
            BriturnColourWheel(hue: $hue, saturation: $saturation,
                               knobSize: layout.briturnKnobSize, hueSteps: layout.briturnHueSteps,
                               onBegin: begin, onEnd: { release(tone: true) })
                .frame(maxWidth: layout.briturnWheelSize, maxHeight: layout.briturnWheelSize)
        }
    }

    // MARK: - Values

    private var level: Int { Int(brightness.rounded()) }
    private var whiteChange: BriturnAdjustment { .white(cct: Int(cct.rounded()), brightness: level) }
    private var colourChange: BriturnAdjustment {
        .colour(BriturnColour.rgb(hue: hue, saturation: saturation), brightness: level)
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
            dispatch(newMode == .white ? whiteChange : colourChange)
        })
    }

    // MARK: - Sending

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
                dispatch(activeMode(subject) == .white ? whiteChange : colourChange)
            } else {
                dispatch(.brightness(level))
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
                seed()
            }
        }
    }

    /// Mirrors the light's reported state into the controls.
    private func seed() {
        guard let state = subject?.state else { return }
        brightness = Double(state.brightnessPercent)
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

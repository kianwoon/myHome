import BriturnCloud
import SwiftUI

/// Brightness, white temperature and colour for one light or a whole group.
/// These sit in scrolling lists, so a touch that brushes a slider or the wheel
/// while scrolling must not reach a light: moving a control only adjusts a
/// draft, and the value goes out once, on Set (or on a mode switch). Cancel
/// drops the draft. Disabled while a send is in flight, and when the light is
/// off or offline.
struct BriturnControlsView: View {
    @ObservedObject var model: BriturnModel
    let title: String
    let supportsBrightness: Bool
    let supportsWhite: Bool
    let supportsColour: Bool
    /// Whether any targeted light is online and lit.
    let isLit: Bool
    /// The state the controls mirror (nil until the cloud reports one).
    let state: BriturnState?
    /// Returns whether the change was accepted.
    let send: (BriturnAdjustment) async -> Bool

    private enum Mode: Hashable { case white, colour }

    @State private var brightness = Double(BriturnControlRange.percent.upperBound)
    @State private var cct = BriturnControlsView.cctMidpoint
    @State private var hue = 0.0
    @State private var saturation = 0.0
    @State private var mode: Mode = .white
    @State private var seeded = false
    /// A draft exists: brightness and/or the white temperature or colour was moved, not yet sent.
    @State private var draftLevel = false
    @State private var draftTone = false
    @State private var holdUntil = Date.distantPast

    private static let percentSpan = Double(BriturnControlRange.percent.lowerBound)...Double(BriturnControlRange.percent.upperBound)
    private static let cctSpan = Double(BriturnControlRange.cct.lowerBound)...Double(BriturnControlRange.cct.upperBound)
    private static let cctMidpoint = (cctSpan.lowerBound + cctSpan.upperBound) / 2

    private var enabled: Bool { isLit && model.busyID == nil }
    private var hasDraft: Bool { draftLevel || draftTone }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if supportsBrightness {
                labelled("briturn.control.brightness", systemImage: "sun.max") {
                    Slider(value: $brightness, in: Self.percentSpan, onEditingChanged: touched { draftLevel = true })
                }
            }
            if supportsWhite && supportsColour {
                Picker(title, selection: modeBinding) {
                    Text("briturn.control.white").tag(Mode.white)
                    Text("briturn.control.colour").tag(Mode.colour)
                }
                .pickerStyle(.segmented)
            }
            if activeMode == .white && supportsWhite {
                labelled("briturn.control.temperature", systemImage: "thermometer.medium") {
                    HStack {
                        Text("briturn.control.warm").font(.caption2)
                        Slider(value: $cct, in: Self.cctSpan, onEditingChanged: touched { draftTone = true })
                        Text("briturn.control.cool").font(.caption2)
                    }
                }
            }
            if activeMode == .colour && supportsColour, let layout = model.layout {
                BriturnColourWheel(hue: $hue, saturation: $saturation,
                                   knobSize: layout.briturnKnobSize, hueSteps: layout.briturnHueSteps,
                                   onBegin: { draftTone = true })
                    .frame(maxWidth: layout.briturnWheelSize)
                    .frame(maxWidth: .infinity)
            }
            if hasDraft {
                HStack {
                    Button("common.cancel", role: .cancel, action: discardDraft)
                    Spacer()
                    Button("common.set", action: sendDraft).buttonStyle(.borderedProminent)
                }
                .buttonStyle(.borderless)
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : (model.layout?.briturnDisabledOpacity ?? 1))
        .onAppear(perform: seed)
        .onChange(of: state) { _, _ in
            // Not over an unsent draft, and not while the cloud readback may still lag
            // the value just sent (it would snap the control back).
            if !hasDraft && Date() >= holdUntil { seed() }
        }
    }

    // MARK: - Values

    private var level: Int { Int(brightness.rounded()) }
    private var whiteChange: BriturnAdjustment { .white(cct: Int(cct.rounded()), brightness: level) }
    private var colourChange: BriturnAdjustment {
        .colour(BriturnColour.rgb(hue: hue, saturation: saturation), brightness: level)
    }

    /// The mode shown: the only one the lights support, else the user's pick.
    private var activeMode: Mode {
        if supportsColour && !supportsWhite { return .colour }
        if supportsWhite && !supportsColour { return .white }
        return mode
    }

    private var modeBinding: Binding<Mode> {
        Binding(get: { mode }, set: { newMode in
            mode = newMode
            draftLevel = false
            draftTone = false
            dispatch(newMode == .white ? whiteChange : colourChange)
        })
    }

    /// Slider callback: a touch on the slider starts a draft; nothing is sent.
    private func touched(_ mark: @escaping () -> Void) -> (Bool) -> Void {
        { began in if began { mark() } }
    }

    /// Set: one send. A moved tone carries the brightness with it; a moved
    /// brightness alone sends only the level.
    private func sendDraft() {
        let change: BriturnAdjustment
        if draftTone {
            change = activeMode == .white ? whiteChange : colourChange
        } else {
            change = .brightness(level)
        }
        draftLevel = false
        draftTone = false
        dispatch(change)
    }

    private func discardDraft() {
        draftLevel = false
        draftTone = false
        seed()
    }

    /// Sends, holds off readback reseeding for the lag window, and on failure
    /// puts the controls back to what the light reports.
    private func dispatch(_ change: BriturnAdjustment) {
        holdUntil = Date().addingTimeInterval(model.readbackHoldOff)
        Task {
            if await !send(change) {
                holdUntil = .distantPast
                seed()
            }
        }
    }

    /// Mirrors the light's reported state into the controls.
    private func seed() {
        guard let state = state else { return }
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

    private func labelled<Content: View>(_ key: LocalizedStringKey, systemImage: String,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(key, systemImage: systemImage).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }
}

extension BriturnGroupView {
    /// Group-wide controls, shown at the top of the expanded group.
    var controls: some View {
        BriturnControlsView(model: model, title: group.title,
                            supportsBrightness: group.supportsBrightness,
                            supportsWhite: group.supportsWhite, supportsColour: group.supportsColour,
                            isLit: group.isOn, state: group.representativeState,
                            send: { await model.adjust(group, $0) })
    }
}

extension BriturnRowView {
    /// Controls for this one light.
    var controls: some View {
        BriturnControlsView(model: model, title: row.device.name,
                            supportsBrightness: row.supportsBrightness,
                            supportsWhite: row.supportsWhite, supportsColour: row.supportsColour,
                            isLit: row.isControllable && row.isOn == true, state: row.state,
                            send: { await model.adjust(row, $0) })
    }
}

import BriturnCloud
import KEFControl
import SwiftUI
import TuyaCloud

/// The value control for a step's action, drawn from the target's own data:
/// on/off for power and boolean datapoints, a picker over a datapoint's
/// options, a slider over its range, sliders and a colour well for lights.
/// It reports each change as a whole new action.
struct SceneValueControl: View {
    let action: MobileSceneAction
    let options: SceneOptions
    let target: HomeTarget?
    let onChange: (MobileSceneAction) -> Void

    private var percent: ClosedRange<Int> { BriturnControlRange.percent }

    var body: some View {
        switch action {
        case .power(let on):
            onOffPicker(on) { onChange(.power($0)) }
        case .datapoint(let dpId, let value):
            if let control = options.datapoints(for: target).first(where: { $0.dpId == dpId }) {
                datapointControl(control, value: value)
            } else {
                Text(dpId).foregroundStyle(.glassSubtext)
            }
        case .light(let look):
            lightControl(look)
        case .input(let input):
            inputPicker(input)
        case .volume(let level):
            percentSlider("speaker.volume", level, in: options.volumeRange(target)) { onChange(.volume($0)) }
        case .mute(let muted):
            onOffPicker(muted) { onChange(.mute($0)) }
        case .wait, .unsupported:
            EmptyView()
        }
    }

    private func onOffPicker(_ on: Bool, change: @escaping (Bool) -> Void) -> some View {
        Picker("scene.step.value", selection: Binding(get: { on }, set: change)) {
            Text(SceneOptions.onOff(true)).tag(true)
            Text(SceneOptions.onOff(false)).tag(false)
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Speakers

    /// The same inputs as the speaker's own page, plus the saved one when it is not among them.
    private func inputPicker(_ saved: String) -> some View {
        Picker("scene.step.value", selection: Binding(get: { saved }, set: { onChange(.input($0)) })) {
            if !KEFInput.selectable.contains(where: { $0.wireValue == saved }) {
                Text(KEFInput(wireValue: saved).label).tag(saved)
            }
            ForEach(KEFInput.selectable, id: \.wireValue) { Text($0.label).tag($0.wireValue) }
        }
    }

    // MARK: - Datapoints

    @ViewBuilder private func datapointControl(_ control: DatapointControl, value: TuyaJSON) -> some View {
        let dpId = control.dpId
        switch control.kind {
        case .boolean:
            onOffPicker(value.boolValue ?? true) { onChange(.datapoint(dpId: dpId, value: .bool($0))) }
        case .choice(let choices):
            let saved = value.stringValue ?? ""
            Picker("scene.step.value", selection: Binding(
                get: { saved }, set: { onChange(.datapoint(dpId: dpId, value: .string($0))) })) {
                // A saved option the spec no longer lists keeps a tag, or the picker shows blank.
                ForEach(choices.contains(saved) ? choices : choices + [saved], id: \.self) {
                    Text(TuyaDPSpec.readable($0)).tag($0)
                }
            }
        case .number(let range):
            let raw = Int((value.numberValue ?? Double(range.min)).rounded())
            let change: (Int) -> Void = { onChange(.datapoint(dpId: dpId, value: .int($0))) }
            if let timer = range.countdownRule(code: control.code) {
                TimerRow(title: control.label, rule: timer, current: raw, onSet: change)
            } else {
                numberSlider(range, raw: raw, change: change)
            }
        case .text, .autoOff:
            EmptyView()
        }
    }

    private func numberSlider(_ range: TuyaValueRange, raw: Int, change: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading) {
            LabeledContent("scene.step.value", value: range.formatted(raw: raw))
            Slider(value: Binding(
                get: { min(max(range.display(raw), range.displayMin), range.displayMax) },
                set: { change(range.snappedRaw(fromDisplay: $0)) }),
                   in: range.displayMin...range.displayMax, step: range.displayStep)
        }
    }

    // MARK: - Lights

    @ViewBuilder private func lightControl(_ look: LightLook) -> some View {
        switch look {
        case .brightness(let level):
            percentSlider("scene.choice.brightness", level) { onChange(.light(.brightness($0))) }
        case .white(let cct, let level):
            percentSlider("scene.choice.white", cct) { onChange(.light(.white(cct: $0, brightness: level))) }
            percentSlider("scene.choice.brightness", level) { onChange(.light(.white(cct: cct, brightness: $0))) }
        case .colour(let hex, let level):
            ColorPicker("scene.choice.colour", selection: Binding(
                get: { Self.colour(hex) }, set: { onChange(.light(.colour(hex: Self.hex($0) ?? hex, brightness: level))) }),
                        supportsOpacity: false)
            percentSlider("scene.choice.brightness", level) { onChange(.light(.colour(hex: hex, brightness: $0))) }
        }
    }

    /// `range` nil = the whole percent range.
    private func percentSlider(_ title: LocalizedStringKey, _ level: Int, in range: ClosedRange<Int>? = nil,
                               change: @escaping (Int) -> Void) -> some View {
        let held = range ?? percent
        return VStack(alignment: .leading) {
            LabeledContent(title, value: String(localized: "scene.percent \(level)"))
            Slider(value: Binding(get: { Double(level) }, set: { change(Int($0.rounded())) }),
                   in: Double(held.lowerBound)...Double(max(held.upperBound, held.lowerBound + 1)), step: 1)
        }
    }

    private static func colour(_ hex: String) -> Color {
        let full = Double(BriturnControlRange.channelMax)
        guard let rgb = BriturnColour.parse(hex) else { return .white }
        return Color(red: Double(rgb.red) / full, green: Double(rgb.green) / full, blue: Double(rgb.blue) / full)
    }

    private static func hex(_ color: Color) -> String? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        let full = CGFloat(BriturnControlRange.channelMax)
        return BriturnColour.hex((Int((red * full).rounded()), Int((green * full).rounded()), Int((blue * full).rounded())))
    }
}

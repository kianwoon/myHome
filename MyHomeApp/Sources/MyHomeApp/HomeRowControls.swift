// Right-hand controls of the native window's device rows. Each one is a small
// system control (slider, switch, segmented picker) that writes through the
// same DeviceStore / DeviceController calls the old cards use. System colours
// only; the row's look comes from HomeShared.swift.
import SwiftUI
import MyHomeCore
import HomeReach
import KEFControl
import CastControl

/// Slider with a trailing value readout. Follows `value` unless it is being
/// dragged; commits once, when the drag ends. No retries. A nil `value` is an
/// unknown level: no number is shown or spoken, and nothing is committed until
/// the user moves the slider.
struct HomeLevelSlider: View {
    let value: Double?
    let range: ClosedRange<Double>
    var step: Double?
    /// Nil: the slider takes the room there is.
    var width: CGFloat? = HomeLevelSlider.standardWidth
    /// A row slider's width when no look is configured.
    static let standardWidth: CGFloat = 150
    /// False for a light / fan that is off: its slider reads neutral grey, not accent.
    var active = true
    let label: String
    /// What VoiceOver says for a level, where the slider's own percent is not enough (tile slider only).
    var spokenValue: ((Double) -> String)?
    /// A change makes the slider take `value` again, even when `value` itself did not change.
    var reseed = 0
    /// Told when a drag starts (true) and ends (false).
    var dragChanged: ((Bool) -> Void)?
    let text: (Double) -> String
    let commit: (Double) -> Void
    @State private var level: Double = 0
    @State private var dragging = false
    /// The user moved a slider that had no value: the level is theirs from then on.
    @State private var moved = false
    /// Set by a tile: draw the design board's slider in its colours instead of the native one.
    @Environment(\.homeSliderLook) private var tileLook

    private var unknown: Bool { value == nil && !moved }

    private var userLevel: Binding<Double> {
        Binding(get: { level }, set: { new in
            if new != level { moved = true }
            level = new
        })
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let tileLook {
                    HomeTileSlider(level: userLevel, range: range, step: step, colours: tileLook, label: label,
                                   spokenValue: unknown ? ReachText(.unknown).string : spokenValue?(level),
                                   editing: editing)
                } else {
                    slider
                        .tint(active ? nil : Color.gray)
                        .controlSize(.small)
                        .accessibilityLabel(label)
                        .accessibilityValue(Text(ReachText(.unknown).string), isEnabled: unknown)
                }
            }
            .frame(width: width)
            Text(unknown ? homeUnknownLevel : text(level))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .onAppear { if let value { level = value } }
        .onChange(of: value) { _, new in
            if new == nil, !dragging { moved = false }
            if !dragging, let new { level = new }
        }
        .onChange(of: reseed) { _, _ in
            if !dragging, let value { level = value }
        }
    }

    @ViewBuilder
    private var slider: some View {
        if let step {
            Slider(value: userLevel, in: range, step: step, onEditingChanged: editing)
        } else {
            Slider(value: userLevel, in: range, onEditingChanged: editing)
        }
    }

    private func editing(_ isEditing: Bool) {
        dragging = isEditing
        dragChanged?(isEditing)
        // A click on an unknown slider that moved nothing must not send its resting position.
        if !isEditing, !unknown { commit(level) }
    }
}

/// Small switch with the row title as its accessibility label.
struct HomeRowSwitch: View {
    let title: String
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: set))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

func homePercent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

/// Shown in place of a level nobody has reported, as the speaker cards show an unknown volume.
let homeUnknownLevel = "–"

/// Open / Close / Stop, the curtain's own action dp (same call as the old card).
/// Momentary buttons: a curtain has no on/off, so nothing is ever shown selected.
struct HomeCurtainControl: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState

    /// Open, Close, Stop in the order the buttons read.
    private static let order: [CoverAction] = [.open, .close, .stop]

    /// Set by a tile: draw the design board's full-width bar instead of the native control group.
    @Environment(\.homeSegmentLook) private var tileLook

    var body: some View {
        if let key = state.curtainActionKey, let tileLook {
            HomeTileSegments(items: Self.order, colours: tileLook,
                             title: { $0.rawValue.capitalized },
                             accessibilityLabel: { "\(store.displayTitle(for: device)) \($0.rawValue)" }) { action in
                Task { await store.dashboardCoverButton(device, key: key, value: action.rawValue) }
            }
        } else if let key = state.curtainActionKey {
            ControlGroup {
                ForEach(Self.order, id: \.self) { action in
                    Button(action.rawValue.capitalized) {
                        Task { await store.dashboardCoverButton(device, key: key, value: action.rawValue) }
                    }
                    .accessibilityLabel("\(store.displayTitle(for: device)) \(action.rawValue)")
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }
}

/// Fan speed over the device's real range, plus the power switch.
struct HomeFanControl: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    let state: DeviceState
    /// False on a tile, where the icon is the switch.
    var showsSwitch = true
    var sliderWidth: CGFloat = 150

    /// Speed dp can be local-only; a cloud status without it leaves no control.
    private var speedWritable: Bool {
        !(store.statusViaCloud[device.id] == true && !state.hasNumericFanSpeed)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let key = state.fanSpeedKey {
                HomeLevelSlider(value: Double(state.fanSpeed), range: 1...Double(state.fanSpeedMax), step: 1,
                                width: sliderWidth, active: store.isOn(device),
                                label: "\(store.displayTitle(for: device)) speed",
                                text: { "\(Int($0.rounded()))" }) { value in
                    let level = Int(value.rounded())
                    Task {
                        await store.dashboardSetDps(device, [key: level],
                                                    optimistic: [key: .number(Double(level))], as: .fanSpeed(level))
                    }
                }
                .disabled(!speedWritable)
            }
            if showsSwitch {
                if store.isPlainTuya(device) {
                    TuyaPowerControl(device: device, compact: true)
                } else {
                    HomeRowSwitch(title: store.displayTitle(for: device), isOn: store.isOn(device)) { on in
                        Task { await store.dashboardPower(device, to: on) }
                    }
                }
            }
        }
    }
}

/// KEF speaker: volume up to the speaker's ceiling, and standby / active.
struct HomeKEFControl: View {
    @EnvironmentObject private var store: DeviceStore
    @StateObject private var runner = KEFCommandRunner()
    let device: Device
    /// False on a tile, where the icon is the switch.
    var showsSwitch = true
    var sliderWidth: CGFloat = 150

    private var writable: Bool { store.reachability(for: device) != .offline && store.kefState(for: device) != nil }

    var body: some View {
        HStack(spacing: 12) {
            HomeLevelSlider(value: store.kefState(for: device)?.volume.map(Double.init),
                            range: 0...Double(store.kefVolumeCeiling(for: device)), step: 1, width: sliderWidth,
                            label: "\(store.displayTitle(for: device)) volume", text: homePercent) { value in
                Task { await runner.run(.volume(Int(value.rounded())), on: device) }
            }
            .disabled(!writable || store.kefState(for: device)?.volume == nil)
            if showsSwitch {
                HomeRowSwitch(title: store.displayTitle(for: device), isOn: store.kefPower(for: device) == true) { on in
                    Task { await runner.run(.power(on), on: device) }
                }
                .disabled(!writable)
            }
        }
    }
}

/// Cast speaker: volume only, as its card does.
struct HomeCastControl: View {
    @EnvironmentObject private var store: DeviceStore
    @StateObject private var runner = KEFCommandRunner()
    let device: Device
    var sliderWidth: CGFloat = 150

    var body: some View {
        let range = store.castConfig.volumeRange
        let state = store.castState(for: device)
        HomeLevelSlider(value: state?.volume.map(Double.init),
                        range: Double(range.lowerBound)...Double(range.upperBound), step: 1, width: sliderWidth,
                        label: "\(store.displayTitle(for: device)) volume", text: homePercent) { value in
            Task { await runner.run(.volume(Int(value.rounded())), on: device) }
        }
        .disabled(store.reachability(for: device) == .offline || state?.volume == nil)
    }
}

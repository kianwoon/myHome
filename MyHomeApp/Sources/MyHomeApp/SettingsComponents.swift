// baseline-guard:allow new source file, no prior baseline
// The Settings window's shared building blocks. Every repeated element (an account's signed-in row,
// a result line, a section footnote, a value stepper, a slider row) is ONE view here, so it looks
// the same on every tab. Sizes come from MacTheme.plist `Glow.settings`; colours are the system's.
import MyHomeCore
import SwiftUI

// MARK: - Account row

/// What an account row reports.
enum SettingsAccountState: Equatable {
    case signedIn(String)
    case reLinkRequired
    case signedOut
}

/// "Signed in as …" row for any cloud account: the icon carries the colour, the words stay in the
/// standard colour and size, and the one action sits on the right as a standard (bordered) button.
struct SettingsAccountStatus: View {
    let state: SettingsAccountState
    /// The trailing button's title; nil shows no button.
    var actionTitle: String?
    var actionDisabled = false
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: SettingsSpacing.row) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(text)
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action)
                    .disabled(actionDisabled)
            }
        }
    }

    private var symbol: String {
        switch state {
        case .signedIn: return "checkmark.circle.fill"
        case .reLinkRequired: return "exclamationmark.triangle.fill"
        case .signedOut: return "circle"
        }
    }

    private var tint: Color {
        switch state {
        case .signedIn: return .green
        case .reLinkRequired: return .orange
        case .signedOut: return .secondary
        }
    }

    // allow-hardcode: UI copy.
    private var text: String {
        switch state {
        case .signedIn(let masked): return "Signed in as \(masked)"
        case .reLinkRequired: return "Re-link required — sign in again"
        case .signedOut: return "Not signed in"
        }
    }
}

// MARK: - Result message

/// A working / success / failure / warning / info line under a control.
enum SettingsResult: Equatable {
    case working(String)
    case success(String)
    case failure(String)
    case warning(String)
    case info(String)
}

/// One look for every result line: caption size, a coloured icon, secondary text.
struct SettingsResultMessage: View {
    let result: SettingsResult

    init(_ result: SettingsResult) {
        self.result = result
    }

    var body: some View {
        HStack(spacing: SettingsSpacing.caption) {
            if case .working = result {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            Text(text).foregroundStyle(.secondary)
        }
        .font(.caption)
        .textSelection(.enabled)
    }

    private var text: String {
        switch result {
        case .working(let text), .success(let text), .failure(let text), .warning(let text), .info(let text):
            return text
        }
    }

    private var symbol: String {
        switch result {
        case .working, .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .failure: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch result {
        case .working, .info: return .secondary
        case .success: return .green
        case .failure: return .red
        case .warning: return .orange
        }
    }
}

// MARK: - Spacing

/// Gaps used by the shared rows here, from MacTheme.plist `Glow.settings`; without the plist the
/// system's default stack spacing applies.
enum SettingsSpacing {
    static var row: CGFloat? { MacTheme.look.map { CGFloat($0.settings.rowSpacing) } }
    static var caption: CGFloat? { MacTheme.look.map { CGFloat($0.settings.captionSpacing) } }
}

// MARK: - Footnote

/// A section footer or explanatory note: caption, secondary, always left-aligned.
struct SettingsFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
    }
}

// MARK: - Value stepper

/// A stepper row laid out like `LabeledContent`: the title on the left, the value and the stepper
/// on the right, so the value is never part of the label.
struct SettingsValueStepper<Value: Strideable>: View {
    let title: String
    let valueText: String
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value.Stride

    init(_ title: String, valueText: String, value: Binding<Value>, range: ClosedRange<Value>, step: Value.Stride) {
        self.title = title
        self.valueText = valueText
        _value = value
        self.range = range
        self.step = step
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: SettingsSpacing.row) {
                Text(valueText).monospacedDigit()
                Stepper(title, value: $value, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
}

extension SettingsValueStepper where Value == Int {
    init(_ title: String, valueText: String, value: Binding<Int>, range: ClosedRange<Int>) {
        self.init(title, valueText: valueText, value: value, range: range, step: 1)
    }
}

// MARK: - Slider row

/// A slider row: title on the left, then a slider column and a value column whose widths come from
/// MacTheme.plist `Glow.settings`, so every slider in Settings starts at the same x. Without the
/// plist (a bare `swift run`) the slider simply takes the room it has.
struct SettingsSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let valueText: String
    var minLabel: String?
    var maxLabel: String?
    var onEditingChanged: (Bool) -> Void = { _ in }

    private var metrics: MacGlowLook.Settings? { MacTheme.look?.settings }

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 0)
            slider
                .frame(width: metrics.map { CGFloat($0.sliderWidth) })
            Text(valueText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: metrics.map { CGFloat($0.valueWidth) }, alignment: .trailing)
        }
    }

    // A Slider given end-label closures reserves room for them even when they are empty, which
    // shrank every unlabelled slider below the configured column; only labelled ones use that form.
    @ViewBuilder private var slider: some View {
        if minLabel == nil && maxLabel == nil {
            if let step {
                Slider(value: $value, in: range, step: step, onEditingChanged: onEditingChanged)
                    .labelsHidden()
                    .accessibilityLabel(title)
            } else {
                Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
        } else if let step {
            Slider(value: $value, in: range, step: step, label: { EmptyView() },
                   minimumValueLabel: { endLabel(minLabel) }, maximumValueLabel: { endLabel(maxLabel) },
                   onEditingChanged: onEditingChanged)
                .accessibilityLabel(title)
        } else {
            Slider(value: $value, in: range, label: { EmptyView() },
                   minimumValueLabel: { endLabel(minLabel) }, maximumValueLabel: { endLabel(maxLabel) },
                   onEditingChanged: onEditingChanged)
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder private func endLabel(_ label: String?) -> some View {
        if let label { Text(label).font(.caption) }
    }
}

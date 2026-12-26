import PlugTimer
import SwiftUI

/// A plug timer in the list: its name and the length the plug reports. Tapping opens `TimerSheet`;
/// `onSet` gets the seconds once, when Set is pressed.
struct TimerRow: View {
    let title: String
    let rule: TimerRule
    /// Seconds the plug reports; nil until they are read.
    let current: Int?
    let onSet: (Int) -> Void

    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            LabeledContent(title) {
                HStack {
                    Text(current.map(timerText) ?? "")
                    Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current == nil)
        .sheet(isPresented: $editing) {
            TimerSheet(title: title, rule: rule, start: current ?? 0, onSet: onSet)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Auto-off: its switch, and how long after each turn-on the plug goes off.
struct AutoOffRows: View {
    /// The setting as the plug holds it; nil until it is read, empty when it was never set.
    let encoded: String?
    let onSet: (InchingSetting) -> Void

    private var setting: InchingSetting? { encoded.flatMap { InchingSetting(base64: $0) } }

    var body: some View {
        Toggle("timer.autoOff", isOn: Binding(
            get: { setting?.enabled ?? false },
            set: { onSet(.switched(setting, on: $0)) }))
            .disabled(!(encoded.map(InchingSetting.canReplace) ?? false))
        if let setting, setting.seconds > 0 {
            TimerRow(title: String(localized: "timer.turnOffAfter"), rule: .autoOff, current: setting.seconds) {
                onSet(setting.lasting($0))
            }
            .disabled(!setting.enabled)
        } else {
            LabeledContent("timer.turnOffAfter") { Text("timer.notSet") }
        }
    }
}

/// Quick choices over hour, minute and second wheels. Both only move a local draft; nothing is sent
/// until Set.
private struct TimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let rule: TimerRule
    let onSet: (Int) -> Void
    @State private var draft: TimerDuration

    init(title: String, rule: TimerRule, start: Int, onSet: @escaping (Int) -> Void) {
        self.title = title
        self.rule = rule
        self.onSet = onSet
        _draft = State(initialValue: TimerDuration(seconds: start, maxSeconds: rule.maxSeconds))
    }

    var body: some View {
        NavigationStack {
            VStack {
                presets
                wheels
                Spacer()
            }
            .padding()
            .glowForm()
            .glowTitle(Text(verbatim: title))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.set") { set() }.disabled(rule.accepted(draft) == nil)
                }
            }
        }
    }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(rule.presets, id: \.self) { seconds in
                    let chosen = draft.total == seconds
                    Button {
                        draft = TimerDuration(seconds: seconds, maxSeconds: rule.maxSeconds)
                    } label: {
                        Text(timerText(seconds)).foregroundStyle(chosen ? OnLook.foreground : .white)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(chosen ? .primary : .gray)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private var wheels: some View {
        HStack {
            wheel("timer.hours", \.hours, draft.hourChoices)
            wheel("timer.minutes", \.minutes, draft.minuteChoices)
            wheel("timer.seconds", \.secondsPart, draft.secondChoices)
        }
    }

    private func wheel(_ name: LocalizedStringKey, _ part: WritableKeyPath<TimerDuration, Int>,
                       _ choices: ClosedRange<Int>) -> some View {
        VStack {
            Text(name).font(.caption).wallpaperText()
            Picker(name, selection: Binding(
                get: { draft[keyPath: part] },
                set: { value in
                    var next = draft
                    next[keyPath: part] = value
                    draft = next.limited
                })) {
                ForEach(choices, id: \.self) { Text($0, format: .number).tag($0) }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
        }
    }

    private func set() {
        guard let seconds = rule.accepted(draft) else { return }
        onSet(seconds)
        dismiss()
    }
}

private func timerText(_ seconds: Int) -> String {
    seconds == 0 ? String(localized: "device.value.off") : TimerDuration.text(seconds)
}

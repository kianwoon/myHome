// Plug timer rows of the inspector: a menu of quick choices whose last item, "Custom…", opens an
// hours / minutes / seconds entry. The menu always shows what the plug reports.
import SwiftUI
import MyHomeCore

struct InspectorTimerRow: View {
    let title: String
    let current: Int
    let rule: TimerRule
    let onSet: (Int) -> Void

    @State private var showingCustom = false

    var body: some View {
        Picker(title, selection: Binding<Int?>(
            get: { current },
            set: { choice in
                if let choice { onSet(choice) } else { showingCustom = true }
            }
        )) {
            ForEach(rule.choices(including: current), id: \.self) { seconds in
                Text(seconds == 0 ? "Off" : TimerDuration.text(seconds)).tag(Int?.some(seconds))
            }
            Divider()
            Text("Custom…").tag(Int?.none)
        }
        .popover(isPresented: $showingCustom, arrowEdge: .bottom) {
            CustomTimerForm(title: title, rule: rule, start: current, onSet: onSet)
        }
    }
}

/// Typed hours, minutes and seconds; nothing is sent until Set.
private struct CustomTimerForm: View {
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
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            Grid(alignment: .leading) {
                part("Hours", $draft.hours)
                part("Minutes", $draft.minutes)
                part("Seconds", $draft.secondsPart)
            }
            if draft.total == nil {
                Text("Maximum \(TimerDuration.text(rule.maxSeconds))").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set") { set() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rule.accepted(draft) == nil)
            }
        }
        .padding()
        .fixedSize()
    }

    private func part(_ name: String, _ value: Binding<Int>) -> some View {
        GridRow {
            Text(name)
            TextField(name, text: digits(value))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
            Stepper(name, value: value, in: 0...rule.maxSeconds).labelsHidden()
        }
    }

    /// Takes every keystroke at once: a number-formatted field keeps the typed text until it loses
    /// focus, so a click on Set would send the length from before.
    private func digits(_ value: Binding<Int>) -> Binding<String> {
        Binding(get: { String(value.wrappedValue) }, set: { typed in
            let digits = typed.filter(\.isWholeNumber)
            value.wrappedValue = digits.isEmpty ? 0 : Int(digits) ?? .max
        })
    }

    private func set() {
        guard let seconds = rule.accepted(draft) else { return }
        onSet(seconds)
        dismiss()
    }
}

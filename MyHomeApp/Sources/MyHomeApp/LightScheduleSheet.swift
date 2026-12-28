import HomeSchedules
import SwiftUI

/// Edits a timer stored in lights: time, days, on or off. Lights keep no name and need at least one day.
/// Closes on Save; the row then shows the progress and whether every light took it.
struct LightScheduleSheet: View {
    let row: ScheduleRow
    let onSave: (LightScheduleEdit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var time: Date
    @State private var days: [Bool]
    /// Nil keeps an action that is not on/off.
    @State private var on: Bool?

    init(row: ScheduleRow, onSave: @escaping (LightScheduleEdit) -> Void) {
        self.row = row
        self.onSave = onSave
        let clock = DateComponents(hour: row.time.hour, minute: row.time.minute)
        _time = State(initialValue: Calendar.current.date(from: clock) ?? Date())
        _days = State(initialValue: Calendar.current.weekdaySymbols.indices.map(row.time.days.contains))
        _on = State(initialValue: row.action.isOn)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Edit Schedule").font(.headline)
                Text(row.ownerName).font(.caption).foregroundStyle(.secondary)
            }
            ScheduleTimeFields(time: $time, days: $days)
            HStack(spacing: 10) {
                Text("Action")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Action", selection: $on) {
                    if row.action.isOn == nil { Text(row.action.text).tag(Bool?.none) }
                    Text("ON").tag(Bool?.some(true))
                    Text("OFF").tag(Bool?.some(false))
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            HStack {
                if !days.contains(true) {
                    Text(SchedulerText.lightNeedsDay.string).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(edit)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!days.contains(true))
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    /// The action goes along only when it changed, so an edit of the time never rewrites it.
    private var edit: LightScheduleEdit {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        let chosen = on.map { ScheduleAction(effect: $0 ? .on : .off, text: $0 ? "On" : "Off") }
        return LightScheduleEdit(
            time: ScheduleTime(hour: clock.hour ?? row.time.hour, minute: clock.minute ?? row.time.minute,
                               days: Set(days.indices.filter { days[$0] })),
            action: on == row.action.isOn ? nil : chosen)
    }
}

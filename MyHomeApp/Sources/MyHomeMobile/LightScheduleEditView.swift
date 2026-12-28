import HomeSchedules
import SwiftUI

/// Edits a timer stored in lights: time, weekdays, on or off. Lights need at least one weekday.
/// Closes on Save; the row then shows the progress and whether every light took it.
struct LightScheduleEditView: View {
    let row: ScheduleRow
    let onSave: (LightScheduleEdit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var time: Date
    @State private var days: Set<Int>
    /// Nil keeps an action that is not on/off.
    @State private var on: Bool?

    init(row: ScheduleRow, onSave: @escaping (LightScheduleEdit) -> Void) {
        self.row = row
        self.onSave = onSave
        let clock = DateComponents(hour: row.time.hour, minute: row.time.minute)
        _time = State(initialValue: Calendar.current.date(from: clock) ?? Date())
        _days = State(initialValue: row.time.days)
        _on = State(initialValue: row.action.isOn)
    }

    var body: some View {
        NavigationStack {
            Form {
                GlowSection {
                    DatePicker("schedule.time", selection: $time, displayedComponents: .hourAndMinute)
                } header: { Text(row.ownerName) }
                GlowSection { WeekdayButtons(days: $days) } header: { Text("schedule.repeat") } footer: {
                    if days.isEmpty { Text(SchedulerText.lightNeedsDay.string) }
                }
                GlowSection("schedule.action") {
                    Picker("schedule.action", selection: $on) {
                        if row.action.isOn == nil { Text(row.action.text).tag(Bool?.none) }
                        Text(ScheduleText.onText()).tag(Bool?.some(true))
                        Text(ScheduleText.offText()).tag(Bool?.some(false))
                    }
                    .pickerStyle(.segmented)
                }
            }
            .glowForm()
            .glowTitle(Text("schedule.edit.title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("schedule.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("schedule.save") {
                        onSave(edit)
                        dismiss()
                    }
                    .disabled(days.isEmpty)
                }
            }
        }
    }

    /// The action goes along only when it changed, so an edit of the time never rewrites it.
    private var edit: LightScheduleEdit {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        let chosen = on.map {
            ScheduleAction(effect: $0 ? .on : .off, text: $0 ? ScheduleText.onText() : ScheduleText.offText())
        }
        return LightScheduleEdit(
            time: ScheduleTime(hour: clock.hour ?? row.time.hour, minute: clock.minute ?? row.time.minute, days: days),
            action: on == row.action.isOn ? nil : chosen)
    }
}

/// The weekdays a schedule repeats on, in the user's week order.
struct WeekdayButtons: View {
    @Binding var days: Set<Int>

    var body: some View {
        let names = ScheduleText.weekdayNames()
        HStack {
            ForEach(ScheduleText.weekdayOrder(), id: \.self) { index in
                let on = days.contains(index)
                Button {
                    if on { days.remove(index) } else { days.insert(index) }
                } label: {
                    Text(index < names.count ? names[index] : "").font(.caption)
                        .foregroundStyle(on ? OnLook.foreground : .white)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(on ? .primary : .gray)
            }
        }
    }
}

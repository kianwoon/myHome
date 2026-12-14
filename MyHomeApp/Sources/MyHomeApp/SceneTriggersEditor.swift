// baseline-guard:allow new source file, no prior baseline
// Settings → Scenes → "Run automatically": the times a scene runs by itself.
// One row per trigger: on/off, a time, the days (S M T W T F S chips with
// Daily / Weekdays / Weekends quick picks) and remove. The scheduler watches the
// scene store, so an edit here re-arms the timer at once.
import SwiftUI
import MyHomeCore

struct SceneTriggersEditor: View {
    @Binding var triggers: [SceneTrigger]
    @AppStorage(AppSettings.sceneTriggerAnnounceKey) private var announce = AppSettings.defaultSceneTriggerAnnounce

    // allow-hardcode: UI copy; chip letters in Calendar weekday order (1 = Sunday).
    private static let chipLetters = ["S", "M", "T", "W", "T", "F", "S"]
    private static let chipNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    // allow-hardcode: the time a newly added trigger starts at.
    private static let newHour = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Run automatically").font(.headline)
            Text("Runs by itself at these times while MyHome is open in the menu bar, and stays quiet unless you turn on speaking below.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach($triggers) { $trigger in
                row($trigger)
                Divider()
            }
            HStack {
                Button("Add a time") { triggers.append(SceneTrigger(hour: Self.newHour, minute: 0)) }
                Spacer()
            }
            .buttonStyle(.borderless)
            if !triggers.isEmpty {
                Toggle("Speak when a scheduled scene runs", isOn: $announce)
                    .font(.caption)
            }
        }
    }

    private func row(_ trigger: Binding<SceneTrigger>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("Enabled", isOn: trigger.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                DatePicker("Time", selection: timeBinding(trigger), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Text(trigger.wrappedValue.summary).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Menu("Days") {
                    Button("Daily") { trigger.wrappedValue.weekdays = SceneTrigger.allDays }
                    Button("Weekdays") { trigger.wrappedValue.weekdays = SceneTrigger.weekdayDays }
                    Button("Weekends") { trigger.wrappedValue.weekdays = SceneTrigger.weekendDays }
                }
                .fixedSize()
                Button { triggers.removeAll { $0.id == trigger.wrappedValue.id } } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Remove this time")
            }
            HStack(spacing: 4) {
                ForEach(1...Self.chipLetters.count, id: \.self) { day in chip(day, trigger) }
                if trigger.wrappedValue.weekdays.isEmpty {
                    Text("Pick at least one day").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .opacity(trigger.wrappedValue.enabled ? 1 : 0.55)
    }

    private func chip(_ day: Int, _ trigger: Binding<SceneTrigger>) -> some View {
        let on = trigger.wrappedValue.weekdays.contains(day)
        return Button {
            if on { trigger.wrappedValue.weekdays.remove(day) } else { trigger.wrappedValue.weekdays.insert(day) }
        } label: {
            Text(Self.chipLetters[day - 1])
                .font(.caption.weight(.semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(on ? Color.primary : Color.secondary.opacity(0.18)))
                .foregroundStyle(on ? Color(nsColor: .windowBackgroundColor) : Color.primary)
        }
        .buttonStyle(.plain)
        .help(Self.chipNames[day - 1])
        .accessibilityLabel(Self.chipNames[day - 1])
        .accessibilityValue(on ? "on" : "off")
    }

    /// The picker works in dates; only the hour and minute are kept.
    private func timeBinding(_ trigger: Binding<SceneTrigger>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: trigger.wrappedValue.hour, minute: trigger.wrappedValue.minute, second: 0, of: Date()) ?? Date()
        }, set: { picked in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: picked)
            trigger.wrappedValue.hour = min(max(parts.hour ?? 0, 0), SceneTrigger.hoursPerDay - 1)
            trigger.wrappedValue.minute = min(max(parts.minute ?? 0, 0), SceneTrigger.minutesPerHour - 1)
        })
    }
}

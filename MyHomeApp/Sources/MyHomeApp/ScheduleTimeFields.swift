import MyHomeCore
import SwiftUI

/// The time and weekdays of a schedule, the same in every schedule form.
struct ScheduleTimeFields: View {
    @Binding var time: Date
    /// Monday first.
    @Binding var days: [Bool]

    var body: some View {
        HStack(spacing: 10) {
            Text("Time")
                .font(.caption)
                .foregroundStyle(.secondary)
            DatePicker(
                "Time",
                selection: $time,
                displayedComponents: .hourAndMinute
            )
            .labelsHidden()
            .datePickerStyle(.field)
            .environment(\.locale, Locale(identifier: "en_GB"))
            Spacer()
            Text("24h")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Days")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { index in
                    Button {
                        days[index].toggle()
                    } label: {
                        Text(DeviceSchedule.dayNames[index])
                            .font(.caption2.weight(.medium))
                            .frame(width: 38, height: 30)
                            .background(Capsule().fill(
                                days[index] ? Color.primary : Color.secondary.opacity(0.15)
                            ))
                            .foregroundStyle(days[index] ? Color(nsColor: .windowBackgroundColor) : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 10) {
                Button("Every day") { days = Array(repeating: true, count: 7) }
                Button("Weekdays") {
                    days = [true, true, true, true, true, false, false]
                }
                Button("Weekend") {
                    days = [false, false, false, false, false, true, true]
                }
            }
            .font(.caption)
            .buttonStyle(.borderless)
        }
    }
}

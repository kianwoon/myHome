// baseline-guard:allow new schedule UI source, no prior baseline
import HomeSchedules
import SwiftUI
import MyHomeCore

/// Cloud-owned timer groups for the selected device. Loaded on appear and
/// reloaded after every add/toggle/delete; the periodic status poll does not
/// touch this list because schedules are slow-moving cloud data.
/// What the shared add/edit sheet should present.
private enum ScheduleSheet: Identifiable {
    case add
    case edit(DeviceSchedule)

    var id: String {
        switch self {
        case .add:
            return "add"
        case .edit(let schedule):
            return schedule.id
        }
    }
}

struct ScheduleSection: View {
    @ObservedObject private var schedules = AppServices.shared.schedules
    /// The details panel has finished opening (HomeInspector `panelSettled`): load only then.
    @Environment(\.panelSettled) private var settled
    let device: Device

    @State private var loading = false
    @State private var sheet: ScheduleSheet?
    @State private var pendingDelete: DeviceSchedule?

    /// Nil until the device's list was read once.
    private var items: [DeviceSchedule]? { schedules.tuya[device.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Schedules")
                    .font(.headline)
                Spacer()
                if loading {
                    ProgressView().controlSize(.small)
                }
                Button("+ Add Schedule") { sheet = .add }
                    .controlSize(.small)
            }

            if let error = schedules.errors[device.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            if items?.isEmpty == true {
                Text("No schedules for this device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(items ?? []) { schedule in
                ScheduleRow(
                    schedule: schedule,
                    device: device,
                    onEdit: { sheet = .edit(schedule) },
                    onDelete: { pendingDelete = schedule }
                )
            }
        }
        .task(id: settled ? device.id : nil) {
            guard settled else { return }
            loading = true
            await schedules.center.refresh(memberIDs: [device.id])
            loading = false
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                AddScheduleSheet(device: device, schedule: nil)
            case .edit(let schedule):
                AddScheduleSheet(device: device, schedule: schedule)
            }
        }
        .alert(
            "Delete schedule?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { presented in if !presented { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { schedule in
            Button("Delete", role: .destructive) {
                pendingDelete = nil
                Task { await schedules.remove(schedule, of: device) }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { schedule in
            Text(schedule.displayName)
        }
    }
}

private struct ScheduleRow: View {
    let schedule: DeviceSchedule
    let device: Device
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { schedule.isEnabled },
            set: { enabled in
                Task { await AppServices.shared.schedules.setEnabled(schedule, of: device, enabled) }
            }
        )
    }

    /// Enum actions keep their semantic color: open/continue/on run (green),
    /// close/off are closed (secondary); unknown enum labels use accent.
    private var actionColor: Color {
        switch schedule.actionLabel.lowercased() {
        case "open", "continue", "on":
            return .green
        case "close", "off":
            return .secondary
        default:
            return .accentColor
        }
    }

    @ViewBuilder private var timeAndSource: some View {
        Text(schedule.time)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        if !schedule.ours {
            Text("Phone")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(schedule.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                // The day pills where they fit; in the narrow details panel, the days as one
                // short line instead (pills squeezed below their size stack letter by letter).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        ForEach(schedule.dayIndexes, id: \.self) { index in
                            Text(DeviceSchedule.dayNames[index])
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.18)))
                        }
                        if schedule.dayIndexes.isEmpty {
                            Text("Once")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        timeAndSource
                    }
                    .fixedSize()
                    // The last choice is drawn even when it does not fit: it truncates, never stacks.
                    HStack(spacing: 4) {
                        Text(schedule.daysText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        timeAndSource
                    }
                    .lineLimit(1)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            Text(schedule.actionLabel)
                .font(.caption2.weight(.bold))
                .foregroundStyle(actionColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(
                    actionColor.opacity(0.12)
                ))
                .fixedSize()

            Toggle("", isOn: enabledBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

            Button(action: onEdit) {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit schedule")

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete schedule")
        }
        .padding(.vertical, 2)
    }
}

struct AddScheduleSheet: View {
    @ObservedObject private var schedules = AppServices.shared.schedules
    @Environment(\.dismiss) private var dismiss
    let device: Device
    let schedule: DeviceSchedule?

    @State private var name: String
    @State private var time: Date
    @State private var days: [Bool]
    /// Nil keeps an action that is not on/off.
    @State private var newAction: Bool?
    @State private var saving = false

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    init(device: Device, schedule: DeviceSchedule?) {
        self.device = device
        self.schedule = schedule
        _name = State(initialValue: schedule?.aliasName ?? "")
        let initialTime = schedule.flatMap { Self.formatter.date(from: $0.time) } ?? Date()
        _time = State(initialValue: initialTime)
        var initialDays = Array(repeating: false, count: 7)
        if let loops = schedule?.loops {
            for (index, character) in loops.prefix(7).enumerated() where character == "1" {
                initialDays[index] = true
            }
        } else {
            initialDays = Array(repeating: true, count: 7)
        }
        _days = State(initialValue: initialDays)
        _newAction = State(initialValue: schedule.map(Self.power) ?? true)
    }

    private var isEditing: Bool { schedule != nil }

    /// The stored on/off; nil when the action is something else.
    private static func power(of schedule: DeviceSchedule) -> Bool? {
        ScheduleSlot(tuya: schedule)?.action.isOn
    }

    /// The action goes along only when it changed, so an edit of the time never rewrites it.
    private var draft: MacSchedules.Draft {
        let stored = schedule.flatMap(Self.power)
        return MacSchedules.Draft(name: name, days: days, time: timeText,
                                  on: isEditing && newAction == stored ? nil : newAction)
    }

    private var timeText: String { Self.formatter.string(from: time) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit Schedule" : "Add Schedule")
                .font(.headline)

            TextField("Name (optional)", text: $name)
                .textFieldStyle(.roundedBorder)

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

            HStack(spacing: 10) {
                Text("Action")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Action", selection: $newAction) {
                    // An action that is not on/off ("Open") stays as stored unless another is picked.
                    if let schedule, Self.power(of: schedule) == nil {
                        Text(schedule.actionLabel).tag(Bool?.none)
                    }
                    Text("ON").tag(Bool?.some(true))
                    Text("OFF").tag(Bool?.some(false))
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
            }

            HStack {
                if let error = schedules.errors[device.id] {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : (isEditing ? "Save" : "Add"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        Task {
            let ok: Bool
            if let schedule {
                ok = await schedules.edit(schedule, of: device, with: draft)
            } else {
                ok = await schedules.add(draft, to: device)
            }
            saving = false
            if ok { dismiss() }
        }
    }
}

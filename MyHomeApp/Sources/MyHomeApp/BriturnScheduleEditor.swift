// On-bulb schedule editor used by the light inspector (HomeInspector+Light.swift).
import AppKit
import HomeSchedules
import SwiftUI
import MyHomeCore

enum BriturnColorUtil {
    static func extractRGB(_ color: Color) -> (red: Int, green: Int, blue: Int)? {
        let ns = NSColor(color).usingColorSpace(.sRGB)
        guard let ns = ns else { return nil }
        return (
            red: Int((ns.redComponent * 255).rounded()),
            green: Int((ns.greenComponent * 255).rounded()),
            blue: Int((ns.blueComponent * 255).rounded())
        )
    }
}

/// On-bulb schedule editor, shared by single lights and groups (a group
/// schedule is written to every member bulb). General rule: the bulb is the
/// authority — load pulls its stored slots, Save replaces all 6 slots and the
/// readback replaces the local list; entries are capped at the bulb's 6 slots.
struct ScheduleEditorSection: View {
    let title: String
    var loadError: String?
    let load: () async -> Bool
    let initial: () -> [DeviceStore.BriturnTimer]
    let save: ([DeviceStore.BriturnTimer]) async -> Bool
    /// True when the schedule holds scene/colour actions we cannot re-encode.
    var readOnly: () -> Bool = { false }
    /// The Scheduler is changing these lights: Save writes the whole list, so the one shown here is then out of date.
    var changedElsewhere = false

    /// The details panel has finished opening (HomeInspector `panelSettled`): load only then.
    @Environment(\.panelSettled) private var settled
    @State private var timers: [DeviceStore.BriturnTimer] = []
    @State private var loaded = false
    @State private var loadFailed = false
    @State private var loading = false
    @State private var saving = false
    @State private var editingIndex: Int?

    private let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.headline)
                if loading || changedElsewhere { ProgressView().controlSize(.small) }
                Spacer()
                if readOnly() {
                    Text("Has a paused, scene or colour timer — change these in the Scheduler")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Add") {
                    guard timers.count < 6 else { return }
                    timers.append(DeviceStore.BriturnTimer(time: "08:00", days: dayNames, action: "on"))
                    editingIndex = timers.count - 1
                }
                .controlSize(.small)
                .disabled(timers.count >= 6 || !loaded || readOnly())
                Button("Reload") { Task { await reload() } }
                    .controlSize(.small)
                    .disabled(loading || saving)
                Button("Save") {
                    Task {
                        saving = true
                        // Re-read from the light so the list shows what it actually holds.
                        if await save(timers) { await reload() }
                        saving = false
                    }
                }
                .controlSize(.small)
                .disabled(saving || !loaded || readOnly())
            }

            if changedElsewhere {
                Text(SchedulerText.panelWaits.string).font(.callout).foregroundStyle(.secondary)
            }

            if loadFailed || loadError != nil {
                Text((loadError ?? "Couldn't read the schedule") + (loadFailed ? " — tap Reload." : ""))
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if !loaded && !loadFailed {
                Text("Loading schedule…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if timers.isEmpty {
                Text("No schedules on this light.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(timers.indices, id: \.self) { index in
                    HStack {
                        Text(timers[index].time)
                            .font(.callout.monospacedDigit())
                        Text(actionLabel(timers[index]))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(daysLabel(timers[index]))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        if timers[index].paused {
                            Text(SchedulerText.paused.string).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !readOnly() {
                            Button("Edit") { editingIndex = index }
                                .controlSize(.small)
                            Button("Delete", role: .destructive) {
                                timers.remove(at: index)
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .opacity(changedElsewhere || loading ? MacTheme.look?.glass.dimmedOpacity ?? 1 : 1)
            }
        }
        .disabled(changedElsewhere || loading)
        .onChange(of: changedElsewhere) { _, changing in
            guard !changing else { return }
            loading = true
            Task {
                await reload()
                // The list is from before the change: never save it.
                if loadFailed { loaded = false }
            }
        }
        .task(id: settled) { if settled, !loaded { await reload() } }
        .sheet(item: $editingIndex) { index in
            BriturnTimerEditor(timer: $timers[index], dayNames: dayNames)
        }
    }

    /// Reads the schedule from the light and refreshes the editable list.
    private func reload() async {
        loading = true
        if await load() {
            timers = initial()
            loaded = true
            loadFailed = false
        } else {
            loadFailed = true
        }
        loading = false
    }

    private func actionLabel(_ timer: DeviceStore.BriturnTimer) -> String {
        switch timer.action {
        case "off": return "Turn Off"
        case "other": return "Scene / colour"
        case "colour":
            return String(format: "Colour (%02X%02X%02X)", timer.r, timer.g, timer.b)
        default: return "Turn On"
        }
    }

    private func daysLabel(_ timer: DeviceStore.BriturnTimer) -> String {
        timer.days.isEmpty ? "once?" : timer.days.map { String($0.prefix(3)) }.joined(separator: " ")
    }
}

extension Int: Identifiable { public var id: Int { self } }

/// One schedule slot editor.
struct BriturnTimerEditor: View {
    @Binding var timer: DeviceStore.BriturnTimer
    let dayNames: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date()
    @State private var selectedDays: Set<String> = []
    @State private var turnsOn = true
    @State private var useColour = false
    @State private var colour = Color.white

    var body: some View {
        VStack(spacing: 14) {
            DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)

            HStack {
                ForEach(dayNames, id: \.self) { day in
                    Button {
                        if selectedDays.contains(day) { selectedDays.remove(day) }
                        else { selectedDays.insert(day) }
                    } label: {
                        Text(day.prefix(2).capitalized)
                            .font(.caption)
                            .padding(6)
                            .background(
                                Circle().fill(selectedDays.contains(day) ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                            )
                            .foregroundStyle(selectedDays.contains(day) ? Color.white : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Picker("Action", selection: $turnsOn) {
                Text("Turn On").tag(true)
                Text("Turn Off").tag(false)
            }
            .pickerStyle(.segmented)

            if turnsOn {
                Toggle("Use colour", isOn: $useColour)
                if useColour {
                    BriturnColorButton(title: "Colour", color: $colour, showsWhiteTab: false)
                }
            }

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Apply") { apply(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { hydrate() }
    }

    private func hydrate() {
        let parts = timer.time.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 {
            var cal = Calendar.current
            cal.locale = Locale(identifier: "en_US_POSIX")
            time = cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date()) ?? Date()
        }
        selectedDays = Set(timer.days)
        turnsOn = timer.action != "off"
        useColour = timer.action == "colour"
        colour = Color(red: Double(timer.r) / 255, green: Double(timer.g) / 255, blue: Double(timer.b) / 255)
    }

    private func apply() {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
        timer.time = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
        timer.days = dayNames.filter { selectedDays.contains($0) }
        if !turnsOn {
            timer.action = "off"
        } else if useColour, let rgb = BriturnColorUtil.extractRGB(colour) {
            timer.action = "colour"
            timer.r = rgb.red
            timer.g = rgb.green
            timer.b = rgb.blue
        } else {
            timer.action = "on"
        }
    }
}

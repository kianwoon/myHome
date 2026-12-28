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

/// On-bulb schedule editor of one light or of a group. General rule: the bulb is
/// the authority — load pulls every light's stored slots into one list, Save
/// writes each light its own timers as edited here, and the readback replaces
/// the local list.
struct ScheduleEditorSection: View {
    @EnvironmentObject private var store: DeviceStore
    let lights: [Device]
    /// The Scheduler is changing these lights: Save writes the whole list, so the one shown here is then out of date.
    let changedElsewhere: Bool

    /// The details panel has finished opening (HomeInspector `panelSettled`): load only then.
    @Environment(\.panelSettled) private var settled
    /// As last read; `timers` is the list being edited.
    @State private var shared = SharedLightTimers([])
    @State private var timers: [DeviceStore.BriturnTimer] = []
    @State private var loaded = false
    @State private var loadFailed = false
    @State private var loading = false
    @State private var saving = false
    /// The timer in the form: a copy of a listed one, or a new one. The list changes only on Apply.
    @State private var editing: DeviceStore.BriturnTimer?

    /// The Scheduler has changed these lights since the list was read.
    @State private var outdated = false
    /// The lights whose unsaved changes that reading again dropped from the list.
    @State private var dropped: Set<String> = []

    private let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    /// Only when nothing else is running: a save or read that ends later would put its older list back.
    private var mustReadAgain: Bool { outdated && !changedElsewhere && !loading && !saving }

    /// A light holds a paused, scene or colour timer, which writing its whole list would lose.
    private var readOnly: Bool { !store.briturnTimersReadOnly.isDisjoint(with: shared.lightIDs) }

    private var unread: [Device] { loaded ? lights.filter { !shared.lightIDs.contains($0.id) } : [] }

    /// The lights that were read and have failed since.
    private var failed: [Device] {
        lights.filter { shared.lightIDs.contains($0.id) && store.briturnTimersError[$0.id] != nil }
    }

    /// Why nothing could be read, or what each light that was read refused since, or whose changes were dropped.
    private var problem: String? {
        if loadFailed {
            guard lights.count == 1, let light = lights.first else { return "No light answered — tap Reload." }
            return (store.briturnTimersError[light.id] ?? "Couldn't read the schedule") + " — tap Reload."
        }
        let lines = failed.compactMap { light in
            store.briturnTimersError[light.id].map { lights.count > 1 ? "\(store.displayTitle(for: light)): \($0)" : $0 }
        }
        if !lines.isEmpty { return lines.joined(separator: "\n") }
        let lost = lights.filter { shared.lightIDs.contains($0.id) && dropped.contains($0.id) }
        return lost.isEmpty ? nil : SchedulerText.panelDropped(names(lost))
    }

    private func names(_ lights: [Device]) -> String { lights.map(store.displayTitle).formatted(.list(type: .and)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if loading || changedElsewhere { ProgressView().controlSize(.small) }
                Spacer()
                if readOnly {
                    Text("Has a paused, scene or colour timer — change these in the Scheduler")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Add") {
                    editing = DeviceStore.BriturnTimer(time: "08:00", days: dayNames, action: "on")
                }
                .controlSize(.small)
                .disabled(!shared.hasRoom(in: timers) || saving || !loaded || readOnly)
                Button("Reload") {
                    // What is said about dropped changes has been seen, unless something else stood in its place.
                    if !loadFailed, failed.isEmpty { dropped.subtract(shared.lightIDs) }
                    Task { await reload(lights) }
                }
                    .controlSize(.small)
                    .disabled(loading || saving)
                Button("Save") { Task { await save() } }
                    .controlSize(.small)
                    .disabled(saving || !loaded || readOnly)
            }

            if changedElsewhere {
                Text(SchedulerText.panelWaits.string).font(.callout).foregroundStyle(.secondary)
            }

            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if !unread.isEmpty {
                Text(SchedulerText.panelUnread(names(unread)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !loaded && !loadFailed && timers.isEmpty {
                Text("Loading schedule…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if loaded && timers.isEmpty {
                Text(lights.count > 1 ? "No schedules on these lights." : "No schedules on this light.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(timers.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline) {
                        words(of: timers[index])
                        Spacer(minLength: 0)
                        if !readOnly {
                            Button("Edit") { editing = timers[index] }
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
        .disabled(changedElsewhere || outdated || loading || saving)
        .onChange(of: changedElsewhere) { _, changing in
            if changing { editing = nil } else { outdated = true }
        }
        .onChange(of: mustReadAgain) { _, must in
            guard must else { return }
            outdated = false
            loading = true
            let unsaved = shared.unsaved(in: timers)
            Task {
                await reload(lights)
                dropped.formUnion(unsaved)
                // The list is from before the change: never save it.
                if loadFailed { loaded = false }
            }
        }
        .task(id: settled) { if settled, !loaded, !loading { await reload(lights) } }
        .sheet(item: $editing) { BriturnTimerEditor(timer: $0, dayNames: dayNames, onApply: put) }
    }

    /// In its own place when it is listed, else at the end.
    private func put(_ timer: DeviceStore.BriturnTimer) {
        if let index = timers.firstIndex(where: { $0.id == timer.id }) {
            timers[index] = timer
        } else {
            timers.append(timer)
        }
    }

    /// The timer on one line, and under it what the Scheduler also notes on its rows.
    private func words(of timer: DeviceStore.BriturnTimer) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(timer.time)
                    .font(.callout.monospacedDigit())
                Text(actionLabel(timer))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(daysLabel(timer))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                if timer.paused {
                    Text(SchedulerText.paused.string).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            if let share = share(timer) {
                Label(share, systemImage: "exclamationmark.circle").font(.caption)
            }
        }
    }

    /// Reads the schedules from these lights and refreshes the editable list. The first time, each light's
    /// timers appear as it answers; nothing can be edited until all have answered or were given up.
    private func reload(_ asked: [Device]) async {
        loading = true
        let read = await store.loadTimers(of: asked) { if !loaded { show($0) } }
        if let read { show(read) }
        loadFailed = read == nil
        loaded = loaded || read != nil
        loading = false
    }

    private func show(_ read: SharedLightTimers) {
        shared = read
        timers = read.timers
    }

    /// Then reads those lights again, so the list shows what they actually hold; the Scheduler does too.
    private func save() async {
        saving = true
        dropped.subtract(shared.lightIDs)
        var latest = shared
        let done = await store.saveTimers(timers, from: &latest, to: lights)
        shared = latest
        let ids = lights.map(\.id)
        Task { await AppServices.shared.schedules.center.refresh(memberIDs: ids) }
        if done { await reload(lights.filter { latest.lightIDs.contains($0.id) }) }
        saving = false
    }

    /// How many of the lights hold the timer, in the Scheduler's words; nil when all that were read do.
    private func share(_ timer: DeviceStore.BriturnTimer) -> String? {
        let count = shared.holderCount(timer)
        guard count < shared.lightIDs.count else { return nil }
        return ScheduleWording().share(count, of: lights.count, unread: unread.count)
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
        ScheduleWording().days(Set(timer.days.compactMap(dayNames.firstIndex)))
    }
}

/// One schedule slot editor. Cancel leaves everything as it was.
struct BriturnTimerEditor: View {
    let timer: DeviceStore.BriturnTimer
    let dayNames: [String]
    let onApply: (DeviceStore.BriturnTimer) -> Void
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
                // A light stores a timer without days as an empty slot: saving it would delete it.
                if selectedDays.isEmpty {
                    Text(SchedulerText.lightNeedsDay.string).font(.caption).foregroundStyle(.secondary)
                }
                Button("Apply") { onApply(edited); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedDays.isEmpty)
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

    private var edited: DeviceStore.BriturnTimer {
        var timer = timer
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
        return timer
    }
}

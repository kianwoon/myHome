import SwiftUI
import TuyaCloud

/// The device's cloud timers: time, repeat days and action per row, an enable
/// toggle, tap to edit, swipe to delete (after a confirmation).
struct ScheduleListView: View {
    @StateObject var model: ScheduleModel
    /// Writable controls of the device a schedule can set.
    let actions: [DatapointControl]

    private enum Sheet: Identifiable {
        case add
        case edit(TuyaScheduleItem)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let item): return item.id
            }
        }
    }

    @State private var sheet: Sheet?
    @State private var pendingDelete: TuyaScheduleItem?

    var body: some View {
        List {
            if let errorCode = model.errorCode {
                GlowSection { Text(errorCode).foregroundStyle(Color.glow(.dangerText)) }
            }
            if model.items.isEmpty && !model.loading {
                GlowSection { Text("schedule.empty").foregroundStyle(.glassSubtext) }
            }
            GlowSection {
                ForEach(model.items) { item in
                    ScheduleRow(item: item, spec: model.row.spec, busy: model.busyId != nil,
                                onToggle: { enabled in Task { await model.setEnabled(item, enabled) } })
                        .contentShape(Rectangle())
                        .onTapGesture { sheet = .edit(item) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("schedule.delete", role: .destructive) { pendingDelete = item }
                        }
                }
            }
        }
        .glowForm()
        .glowTitle("schedule.title")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("schedule.add", systemImage: "plus") { sheet = .add }
                    .disabled(actions.isEmpty)
            }
        }
        .overlay { if model.loading && model.items.isEmpty { ProgressView() } }
        .refreshable { await model.load() }
        .task { await model.load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: ScheduleEditView(model: model, actions: actions, item: nil)
            case .edit(let item): ScheduleEditView(model: model, actions: actions, item: item)
            }
        }
        .confirmationDialog("schedule.delete.confirm", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("schedule.delete", role: .destructive) {
                if let item = pendingDelete { Task { await model.remove(item) } }
                pendingDelete = nil
            }
            Button("schedule.cancel", role: .cancel) { pendingDelete = nil }
        }
    }
}

/// Words for a schedule, shared by the list and the editor.
enum ScheduleText {
    /// The clock time in the phone's own format ("8:30 AM" / "08:30").
    static func time(hour: Int, minute: Int, calendar: Calendar = .current) -> String {
        guard let date = calendar.date(from: DateComponents(hour: hour, minute: minute)) else {
            return TuyaScheduleClock.format(hour: hour, minute: minute)
        }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Weekday names per Monday-first index and the order they are shown in.
    static func weekdayNames(calendar: Calendar = .current) -> [String] { TuyaRepeatDays.shortNames(calendar: calendar) }
    static func weekdayOrder(calendar: Calendar = .current) -> [Int] {
        TuyaRepeatDays.orderedIndexes(firstWeekday: calendar.firstWeekday)
    }

    static func repeatSummary(_ days: Set<Int>, calendar: Calendar = .current) -> String {
        TuyaRepeatDays.summary(
            days, names: weekdayNames(calendar: calendar), order: weekdayOrder(calendar: calendar),
            everyDay: String(localized: "schedule.repeat.everyDay"), once: String(localized: "schedule.repeat.once"),
            separator: String(localized: "schedule.repeat.separator"))
    }

    static func onText() -> String { String(localized: "device.value.on") }
    static func offText() -> String { String(localized: "device.value.off") }

    /// "Label: value" for the item's first function; empty when it has none.
    static func action(of item: TuyaScheduleItem, spec: TuyaProductSpec?) -> String {
        guard let function = item.functions.first else { return "" }
        let text = TuyaScheduleAction.describe(function, spec: spec, onText: onText(), offText: offText())
        return String(format: String(localized: "schedule.action.format"), text.label, text.value)
    }
}

private struct ScheduleRow: View {
    let item: TuyaScheduleItem
    let spec: TuyaProductSpec?
    let busy: Bool
    let onToggle: (Bool) -> Void

    private var timeText: String {
        guard let clock = TuyaScheduleClock.parse(item.time) else { return item.time }
        return ScheduleText.time(hour: clock.hour, minute: clock.minute)
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(timeText).font(.title2)
                if !item.aliasName.isEmpty { Text(item.aliasName).font(.subheadline) }
                Text(ScheduleText.repeatSummary(item.days)).font(.subheadline).foregroundStyle(.glassSubtext)
                Text(ScheduleText.action(of: item, spec: spec)).font(.subheadline).foregroundStyle(.glassSubtext)
            }
            Spacer()
            Toggle(isOn: Binding(get: { item.enabled }, set: onToggle)) { EmptyView() }
                .labelsHidden()
                .disabled(busy)
        }
        .foregroundStyle(item.enabled ? Color.primary : .glassSubtext)
    }
}

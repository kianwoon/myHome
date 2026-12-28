import SwiftUI
import TuyaCloud

/// Add or edit one schedule: time, repeat weekdays (none = once) and one
/// action, picked from the device's writable controls with a value that fits
/// the control's schema.
struct ScheduleEditView: View {
    @ObservedObject var model: ScheduleModel
    let actions: [DatapointControl]
    let item: TuyaScheduleItem?

    @Environment(\.dismiss) private var dismiss
    @State private var time = Date()
    @State private var days: Set<Int> = []
    @State private var dpId = ""
    @State private var value: TuyaJSON = .null
    @State private var saving = false
    /// The action the form opened with.
    @State private var seeded: TuyaTimerFunction?

    private var control: DatapointControl? { actions.first { $0.dpId == dpId } }

    /// What to save: the stored action exactly as it is, until the user picks another one.
    private var action: TuyaTimerFunction? {
        let stored = item?.functions.first
        guard control != nil else { return stored }
        let picked = TuyaTimerFunction(code: dpId, value: value)
        return picked == seeded ? stored ?? picked : picked
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorCode = model.errorCode {
                    GlowSection { Text(errorCode).foregroundStyle(Color.glow(.dangerText)) }
                }
                GlowSection {
                    DatePicker("schedule.time", selection: $time, displayedComponents: .hourAndMinute)
                }
                GlowSection("schedule.repeat") { weekdayButtons }
                GlowSection("schedule.action") {
                    if actions.isEmpty {
                        Text("schedule.noactions").foregroundStyle(.glassSubtext)
                    } else {
                        Picker("schedule.action.control", selection: $dpId) {
                            // A stored action the controls below cannot show.
                            if let item = item, let seeded = seeded, seeded.code.isEmpty {
                                Text(ScheduleText.action(of: item, spec: model.row.spec)).tag(seeded.code)
                            }
                            ForEach(actions) { Text($0.label).tag($0.dpId) }
                        }
                        if let control = control { valueEditor(control) }
                    }
                }
            }
            .glowForm()
            .glowTitle(item == nil ? Text("schedule.new.title") : Text("schedule.edit.title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("schedule.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("schedule.save") { save() }.disabled(saving || action == nil)
                }
            }
        }
        .onAppear(perform: seed)
        .onChange(of: dpId) { _ in
            if let control = control, !valueFits(control, value) { value = Self.defaultValue(for: control) }
        }
    }

    private var weekdayButtons: some View {
        let names = ScheduleText.weekdayNames()
        return HStack {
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

    @ViewBuilder private func valueEditor(_ control: DatapointControl) -> some View {
        switch control.kind {
        case .boolean:
            Picker("schedule.action.value", selection: Binding(
                get: { value.boolValue ?? true }, set: { value = .bool($0) })) {
                Text(ScheduleText.onText()).tag(true)
                Text(ScheduleText.offText()).tag(false)
            }
            .pickerStyle(.segmented)
        case .choice(let options):
            Picker("schedule.action.value", selection: Binding(
                get: { value.stringValue ?? "" }, set: { value = .string($0) })) {
                ForEach(options, id: \.self) { Text(TuyaDPSpec.readable($0)).tag($0) }
            }
        case .number(let range):
            let raw = value.numberValue.map { Int($0.rounded()) }
            if let timer = range.countdownRule(code: control.code) {
                TimerRow(title: control.label, rule: timer, current: raw) { value = .int($0) }
            } else {
                ScheduleNumberRow(range: range, raw: raw) { value = .int($0) }
                    .id(control.dpId)
            }
        case .text, .autoOff:
            EmptyView()
        }
    }

    /// First value the control accepts: on, the first option, the range minimum.
    static func defaultValue(for control: DatapointControl) -> TuyaJSON {
        switch control.kind {
        case .boolean: return .bool(true)
        case .choice(let options): return .string(options.first ?? "")
        case .number(let range): return .int(range.min)
        case .text, .autoOff: return .null
        }
    }

    /// Whether the value suits the control's kind (and its options / range).
    private func valueFits(_ control: DatapointControl, _ value: TuyaJSON) -> Bool {
        switch control.kind {
        case .boolean: return value.boolValue != nil
        case .choice(let options): return value.stringValue.map(options.contains) ?? false
        case .number(let range):
            return value.numberValue.map { Int($0.rounded()) >= range.min && Int($0.rounded()) <= range.max } ?? false
        case .text, .autoOff: return false
        }
    }

    /// Fills the form from the edited schedule, or sensible defaults for a new one.
    private func seed() {
        let calendar = Calendar.current
        if let item = item, let clock = TuyaScheduleClock.parse(item.time) {
            time = calendar.date(from: DateComponents(hour: clock.hour, minute: clock.minute)) ?? time
        }
        days = item?.days ?? []
        if let stored = item?.functions.first {
            value = stored.value
            dpId = actions.first { ($0.dpId == stored.code || $0.code == stored.code) && valueFits($0, stored.value) }?.dpId ?? ""
        } else if let first = actions.first {
            value = Self.defaultValue(for: first)
            dpId = first.dpId
        }
        seeded = TuyaTimerFunction(code: dpId, value: value)
    }

    private func save() {
        guard let action = action else { return }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let draft = ScheduleDraft(hour: parts.hour ?? 0, minute: parts.minute ?? 0, days: days,
                                  dpId: action.code, value: action.value)
        saving = true
        Task {
            let done: Bool
            if let item = item { done = await model.update(item, with: draft) } else { done = await model.add(draft) }
            saving = false
            if done { dismiss() }
        }
    }
}

/// A slider over a Value control's range, on the scaled axis; reports the
/// snapped raw value as it moves.
private struct ScheduleNumberRow: View {
    let range: TuyaValueRange
    let raw: Int?
    let onChange: (Int) -> Void

    @State private var draft: Double = 0

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent("schedule.action.value", value: range.formatted(raw: range.snappedRaw(fromDisplay: draft)))
            Slider(value: $draft, in: range.displayMin...range.displayMax, step: range.displayStep)
                .onChange(of: draft) { onChange(range.snappedRaw(fromDisplay: $0)) }
        }
        .onAppear { draft = range.display(raw ?? range.min) }
    }
}

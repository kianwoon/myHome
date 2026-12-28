// Light part of the inspector: one Briturn light or a light group. Writes go
// through the same store paths as the old cards (setBriturn / setBriturnGroupState),
// debounced so a drag sends only the settled value, with the same anti-echo
// hold-off so a stale readback never repaints the controls and gets sent back.
import SwiftUI
import MyHomeCore
import HomeReach

struct InspectorLightSections: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var scheduleCenter = AppServices.shared.schedules.center
    let entry: HomeEntry

    @State private var brightness: Double = 0
    /// False while no light here has reported a level and the user has not set one: no percent is
    /// shown and none is sent.
    @State private var levelKnown = false
    @State private var cct: Double = 0
    @State private var color = Color.white
    @State private var dragging = false
    @State private var lastEdit = Date.distantPast
    @State private var isSyncing = false
    @State private var colorTask: Task<Void, Never>?
    @State private var levelTask: Task<Void, Never>?

    /// A light's level slider inside the panel, narrower than a row's so its switch fits.
    private static var memberSliderWidth: CGFloat? { MacTheme.look.map { CGFloat($0.macTile.memberSliderWidth) } }
    private static let holdOff: TimeInterval = 4
    private static let colorDebounce: UInt64 = 350_000_000
    private static let levelDebounce: UInt64 = 300_000_000
    private static let echoClear: UInt64 = 150_000_000

    private var members: [Device] { entry.members }
    private var groupName: String? { if case .lightGroup(let name, _) = entry { return name } else { return nil } }
    private var controllable: Bool { !store.isUnavailable(entry) }

    var body: some View {
        Section("Light") {
            LabeledContent("Brightness") {
                HStack(spacing: 8) {
                    Slider(value: userBrightness, in: LitBrightness.sliderRange) { isDragging in
                        dragging = isDragging
                        if !isDragging { applyBrightness() }
                    }
                    .accessibilityValue(Text(ReachText(.unknown).string), isEnabled: !levelKnown)
                    Text(levelKnown ? homePercent(brightness) : homeUnknownLevel).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                }
            }
            LabeledContent("White") {
                Slider(value: $cct, in: 0...100) { isDragging in
                    dragging = isDragging
                    if !isDragging { applyCCT(Int(cct.rounded())) }
                }
            }
            LabeledContent("Colour") {
                HStack(spacing: 8) {
                    ForEach(Array(BriturnColorWheel.presets.enumerated()), id: \.offset) { _, preset in
                        swatch(preset)
                    }
                    BriturnColorButton(title: "", color: $color, onCCT: { applyCCT($0) })
                        .help("Full colour wheel")
                }
            }
        }
        .disabled(!controllable)
        .onAppear { sync() }
        .onChange(of: store.briturnStatus) { _ in sync() }
        .onChange(of: color) { newValue in applyColor(newValue) }

        if groupName != nil {
            Section("Lights in this group") {
                // Each light's own level and switch, as the group's expanded row had them.
                ForEach(Array(members.enumerated()), id: \.element.id) { index, light in
                    HomeLightMemberRow(device: light, number: index + 1, panelSliderWidth: Self.memberSliderWidth)
                }
            }
        }

        scheduleSection
    }

    // MARK: Rows

    /// The brightness slider's binding: a move by the user makes the level a known one.
    private var userBrightness: Binding<Double> {
        Binding(get: { brightness }, set: { new in
            if new != brightness { levelKnown = true }
            brightness = new
        })
    }

    /// The level to send with a change; nil (not sent) while it is unknown.
    private var sentLevel: Int? { levelKnown ? Int(brightness.rounded()) : nil }

    private func swatch(_ preset: (r: Double, g: Double, b: Double)) -> some View {
        let swatchColor = Color(red: preset.r / 255, green: preset.g / 255, blue: preset.b / 255)
        return Button { color = swatchColor } label: {
            Circle().fill(swatchColor).frame(width: 16, height: 16)
                .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Set colour")
    }

    @ViewBuilder
    private var scheduleSection: some View {
        if let name = groupName, let first = members.first {
            Section("Schedules") {
                ScheduleEditorSection(
                    title: "",
                    loadError: store.briturnTimersError[first.id],
                    load: { await store.loadBriturnTimers(for: first) },
                    initial: { store.briturnTimers[first.id] ?? [] },
                    save: { timers in await thenRead { await store.saveBriturnGroupTimers(name, timers: timers) } },
                    readOnly: { store.briturnTimersReadOnly.contains(first.id) },
                    changedElsewhere: schedulerIsChanging
                )
                .id(entry.id)
            }
        } else if let light = members.first, !light.isBLE, light.hasAddress {
            Section("Schedules") {
                ScheduleEditorSection(
                    title: "",
                    loadError: store.briturnTimersError[light.id],
                    load: { await store.loadBriturnTimers(for: light) },
                    initial: { store.briturnTimers[light.id] ?? [] },
                    save: { timers in await thenRead { await store.saveBriturnTimers(light, timers: timers) } },
                    readOnly: { store.briturnTimersReadOnly.contains(light.id) },
                    changedElsewhere: schedulerIsChanging
                )
                .id(entry.id)
            }
        }
    }

    private var schedulerIsChanging: Bool { scheduleCenter.isBusy(memberIDs: members.map(\.id)) }

    /// Saves, then has the Scheduler read these lights again.
    private func thenRead(_ save: () async -> Bool) async -> Bool {
        let done = await save()
        let ids = members.map(\.id)
        Task { await AppServices.shared.schedules.center.refresh(memberIDs: ids) }
        return done
    }

    // MARK: Readback

    /// Mirrors the lights' own readback (`briturnPanelReading`); never during a drag or right
    /// after a user edit.
    private func sync() {
        if dragging || Date().timeIntervalSince(lastEdit) < Self.holdOff { return }
        let reading = store.briturnPanelReading(members.map(\.id))
        levelKnown = reading.level != nil
        brightness = reading.level ?? LitBrightness.sliderRange.lowerBound
        guard let s = reading.source else { return }
        isSyncing = true
        if reading.coloured {
            color = Color(red: Double(s.r) / 255, green: Double(s.g) / 255, blue: Double(s.b) / 255)
        } else {
            color = .white
            let total = s.w + s.cool
            if total > 0 { cct = Double(s.cool) / Double(total) * 100 }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.echoClear)
            isSyncing = false
        }
    }

    // MARK: Writes

    private func applyColor(_ newValue: Color) {
        guard !isSyncing, let rgb = BriturnColorUtil.extractRGB(newValue) else { return }
        lastEdit = Date()
        let level = sentLevel
        debounceColor {
            if let name = groupName {
                _ = await store.setBriturnGroupState(name, color: rgb, brightness: level)
            } else if let light = members.first {
                _ = await store.setBriturn(light, color: rgb, brightness: level)
            }
        }
    }

    private func applyCCT(_ value: Int) {
        guard !isSyncing else { return }
        lastEdit = Date()
        let level = sentLevel
        debounceColor {
            if let name = groupName {
                _ = await store.setBriturnGroupState(name, brightness: level, cct: value)
            } else if let light = members.first {
                _ = await store.setBriturn(light, brightness: level, cct: value)
            }
        }
    }

    private func applyBrightness() {
        guard !isSyncing, let level = sentLevel else { return }
        lastEdit = Date()
        levelTask?.cancel()
        levelTask = Task {
            try? await Task.sleep(nanoseconds: Self.levelDebounce)
            guard !Task.isCancelled else { return }
            if let name = groupName {
                await store.dashboardGroupBrightness(name, level)
            } else if let light = members.first {
                await store.dashboardBrightness(light, level)
            }
        }
    }

    private func debounceColor(_ send: @escaping () async -> Void) {
        colorTask?.cancel()
        colorTask = Task {
            try? await Task.sleep(nanoseconds: Self.colorDebounce)
            guard !Task.isCancelled else { return }
            await send()
        }
    }
}

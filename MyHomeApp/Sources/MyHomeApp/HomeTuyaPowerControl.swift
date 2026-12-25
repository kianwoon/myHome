// The power control of a plain Tuya device (design R3, R4, R4a): a switch while its value is live,
// separate Turn on and Turn off buttons when it is not (a blind toggle could switch a heater the wrong
// way), and "Trying…" while a tap is in flight. Every place that writes a Tuya device's power from the
// Mac window or menu bar uses this one view, so they cannot disagree.
import SwiftUI
import MyHomeCore

struct TuyaPowerControl: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device
    /// Smaller controls for the menu bar and rows.
    var compact = false
    /// The panel lists a fan's light apart, so its switch is the fan's alone; elsewhere one switch
    /// stands for both.
    var powerOnly = false

    var body: some View {
        if store.isTrying(device) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(ReachText(.trying).string).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            switch store.tuyaPower(device).controlStyle {
            case .toggle:
                Toggle(store.displayTitle(for: device), isOn: Binding(
                    get: { powerOnly ? store.power(for: device) == true : store.homeIsOn(device) },
                    set: { on in Task { await store.dashboardPower(device, to: on, powerOnly: powerOnly) } }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(compact ? .mini : .small)
            case .onOffButtons:
                HStack(spacing: 6) {
                    Button(ReachText(.turnOn).string) { Task { await store.dashboardPower(device, to: true) } }
                    Button(ReachText(.turnOff).string) { Task { await store.dashboardPower(device, to: false, powerOnly: powerOnly) } }
                }
                .controlSize(compact ? .mini : .small)
            }
        }
    }
}

/// The line under a Tuya device's control after a tap: "Sent · not confirmed", "Didn't respond · tried
/// cloud and Bluetooth". Empty when the last tap was done or there was none.
struct TuyaTapResultLine: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device

    var body: some View {
        if let text = store.tuyaTapResultText(device) {
            Text(text.string).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The Connection section's labels, from the one shared wording table (the same words on iPhone/iPad).
enum TuyaConnectionLabels {
    static var section: String { ReachText(.sectionConnection).string }
    static var checkAgain: String { ReachText(.checkAgain).string }
    static var whatToTry: String { ReachText(.whatToTry).string }
    static var hideFromHome: String { ReachText(.hideFromHome).string }
}

/// The panel's Connection section (design section 5): one line when the device is ready; otherwise the
/// fact lines, Check again, and what to try. Hide from Home when the device has gone quiet.
struct TuyaConnectionSection: View {
    @EnvironmentObject private var store: DeviceStore
    let device: Device

    var body: some View {
        Section(TuyaConnectionLabels.section) {
            if let status = store.tuyaPageStatus(device) {
                Text(status).fontWeight(store.tuyaConnectionIsReady(device) ? .regular : .semibold)
            }
            if !store.tuyaConnectionIsReady(device) {
                ForEach(store.tuyaFactLines(device), id: \.self) { line in
                    Text(line).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button(TuyaConnectionLabels.checkAgain) { Task { await store.tuyaCheckAgain(device) } }
                        .disabled(store.tuyaReach.probing.contains(device.id) || store.isTrying(device))
                    if store.tuyaReach.probing.contains(device.id) { ProgressView().controlSize(.small) }
                    if store.offersHideFromHome(device) {
                        Button(TuyaConnectionLabels.hideFromHome) { store.hideFromHome(device) }
                    }
                }
                let tries = store.tuyaWhatToTry(device)
                if !tries.isEmpty {
                    Text(TuyaConnectionLabels.whatToTry).font(.callout).fontWeight(.semibold)
                    ForEach(tries, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

import HomeReach
import SwiftUI

/// The first thing on a Tuya device page (docs/reachability-design.md, section 5): the power control,
/// then the line that says how the last tap ended. A live value is a switch; anything else is Turn on
/// and Turn off (R4), with the value the way R5 words it ("Was on · at last report 13 Dec", "Unknown").
/// While a write runs it reads "Trying…" (bounded by `reach.tapBudgetSeconds` in the model). Every
/// word comes from `HomeReach`.
struct DevicePowerSection: View {
    @ObservedObject var model: DeviceModel

    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var presenter: ReachPresenter { .onThisDevice }

    var body: some View {
        let power = model.reach.power
        GlowSection {
            VStack(alignment: .leading, spacing: tile.contentSpacing) {
                HStack(spacing: tile.contentSpacing) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("device.power").font(.headline)
                        Text(valueLine(power)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if model.trying {
                        ProgressView()
                    } else if power.controlStyle == .toggle {
                        Toggle("device.power", isOn: Binding(get: { power.countsAsOn }, set: { _ in
                            // Flips the value that is live now, not the one drawn: an aged-out value sends
                            // nothing and the section redraws into Turn on / Turn off (R4).
                            guard case .live(let live, _) = model.reach.power else { return }
                            Task { await model.setPower(!live) }
                        })).labelsHidden()
                    }
                }
                if power.controlStyle == .onOffButtons { buttons }
                if let result = model.tapResult.flatMap(presenter.tapResult) { resultRow(result) }
            }
            .padding(.vertical, tile.verticalPadding / 2)
        }
    }

    private func valueLine(_ power: PowerKnowledge) -> String {
        model.trying ? ReachText(.trying).string : presenter.powerLine(power, now: Date()).string
    }

    private var buttons: some View {
        HStack(spacing: tile.contentSpacing) {
            ForEach([true, false], id: \.self) { value in
                Button { Task { await model.setPower(value) } } label: {
                    Text(ReachText(value ? .turnOn : .turnOff).string)
                        .font(GlowTheme.font(tile.stateSize, .semibold))
                        .frame(maxWidth: .infinity)
                        .glowMinHeight(tile.pillHeight)
                        .glowGlass(in: Capsule(), interactive: true)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
            }
        }
    }

    /// "Didn't respond · tried cloud" with the no-signal glyph, "Sent · not confirmed" without.
    private func resultRow(_ text: ReachText) -> some View {
        HStack(spacing: tile.pillSpacing) {
            if text.key == .tapResultFailed {
                Image(systemName: tile.noSignalSymbol).font(GlowTheme.font(tile.reachGlyphSize, .semibold))
                    .accessibilityHidden(true)
            }
            Text(text.string).font(.footnote)
        }
        .foregroundStyle(.secondary)
    }
}

/// The Connection section of a Tuya device page (docs/reachability-design.md, section 5). Ready: one
/// line ("Connected · cloud"). Otherwise expanded: the facts this phone has (cloud and Bluetooth;
/// the iPhone has no home Wi-Fi line), Connect to Wi-Fi while the device is nearby and has Wi-Fi,
/// Check again, and What to try (only steps seen to work). A quiet device also offers Hide from Home.
struct DeviceConnectionSection: View {
    @ObservedObject var model: DeviceModel
    /// Opens the Connect to Wi-Fi sheet.
    let onConnectWifi: () -> Void
    /// Hides a quiet device from Home; nil where the page has no Home to hide it from.
    var onHideFromHome: (() -> Void)?
    @State private var showSteps = true

    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var presenter: ReachPresenter { .onThisDevice }

    var body: some View {
        let facts = model.reachFacts()
        let state = HomeReach.state(facts, now: Date(), settings: model.reachSettings)
        if state.isReady {
            GlowSection(content: {
                Label(presenter.pageStatus(facts, now: Date(), settings: model.reachSettings).string,
                      systemImage: tile.cloudSymbol)
            }, header: { Text(ReachText(.sectionConnection).string) })
        } else {
            GlowSection(content: {
                factRows(facts, state: state)
                actions(facts, state: state)
            }, header: { Text(ReachText(.sectionConnection).string) }, footer: {
                if onHideFromHome != nil, state == .goneQuiet { Text("device.hideFromHome.footer") }
            })
        }
    }

    @ViewBuilder private func factRows(_ facts: ReachFacts, state: ReachState) -> some View {
        let lines = presenter.factLines(facts, now: Date())
        if lines.isEmpty {
            Text(presenter.pageStatus(facts, now: Date(), settings: model.reachSettings).string)
        }
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            Label(line.string, systemImage: symbol(for: line.key))
        }
    }

    private func symbol(for key: ReachKey) -> String {
        switch key {
        case .factBluetooth, .bluetoothDevice: return tile.bluetoothSymbol
        default: return tile.cloudSymbol
        }
    }

    @ViewBuilder private func actions(_ facts: ReachFacts, state: ReachState) -> some View {
        if model.canConnectWifi {
            Button("device.wifi.connect", action: onConnectWifi)
        }
        Button {
            Task { await model.checkAgain() }
        } label: {
            HStack {
                Text(ReachText(.checkAgain).string)
                if model.probing { Spacer(); ProgressView() }
            }
        }
        .disabled(model.probing)
        let steps = whatToTry(state)
        if !steps.isEmpty {
            DisclosureGroup(isExpanded: $showSteps) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: tile.contentSpacing) {
                        Text("\(index + 1)").font(.footnote.weight(.bold))
                        Text(step.string).font(.footnote)
                    }
                }
            } label: {
                Text(ReachText(.whatToTry).string)
            }
        }
        if let onHideFromHome, state == .goneQuiet {
            Button(ReachText(.hideFromHome).string, action: onHideFromHome)
        }
    }

    /// Only steps seen to work (R8): rejoin takes a few minutes after Connect to Wi-Fi; bluetooth
    /// reaches about one room, so a device this phone does not hear needs it closer.
    private func whatToTry(_ state: ReachState) -> [ReachText] {
        switch state {
        case .nearby: return [ReachText(.tryRejoin)]
        case .notResponding, .goneQuiet: return [ReachText(.tryCloser)]
        case .checking, .readyLAN, .readyCloud: return []
        }
    }
}

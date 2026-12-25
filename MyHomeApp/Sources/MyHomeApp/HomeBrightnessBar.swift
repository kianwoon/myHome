// The "Brightness" bar (design: docs/lit-lights-brightness/mockup.html): one slider for the lights
// that are on, on Overview (the whole home) and on a room page. Glass, two tiles wide, shown only
// while a light is on. Which lights it writes, and how, is the store's `setLitBrightness`.
import HomeReach
import MyHomeCore
import SwiftUI

/// The bar's state for one page. Kept per page, so a write that is still going is shown again after
/// leaving the page and coming back, and never on another page.
@MainActor
final class HomeBrightnessModel: ObservableObject {
    private static var models: [String: HomeBrightnessModel] = [:]

    static func of(_ scope: String) -> HomeBrightnessModel {
        if let model = models[scope] { return model }
        let model = HomeBrightnessModel()
        models[scope] = model
        return model
    }

    /// The released level, shown until the write returns: lights confirm one by one.
    @Published private(set) var held: Int?
    /// How many lights are being set; nil while idle.
    @Published private(set) var sending: Int?
    @Published private(set) var failed = 0
    @Published var dragging = false
    /// Bumped when the slider should follow the lights' average again.
    @Published private(set) var reseed = 0
    /// What was last shown, so the bar stays through a drag or a write that empties the lit set.
    var last: LitBrightness?
    /// The lights that were lit around the failed write: only another one counts as newly lit.
    private var failedIDs: Set<String> = []
    /// Takes the failure text down after its configured time.
    private var expiry: Task<Void, Never>?
    /// A level released while another was being sent; only the newest is kept.
    private var queued: Int?

    func release(_ percent: Int, devices: [Device], store: DeviceStore, failureSeconds: Double) {
        clearFailure()
        // The bar can outlast the lit set (it is saying who did not respond): nothing to set then.
        if sending == nil, store.litBrightness(in: devices) == nil {
            reseed += 1
            return
        }
        held = percent
        if sending != nil {
            queued = percent
            return
        }
        sending = store.litBrightness(in: devices)?.ids.count ?? 0
        Task {
            var next = percent
            var missed = 0
            var targeted: Set<String> = []
            while true {
                let ids = store.litBrightness(in: devices)?.ids ?? []
                targeted = Set(ids)
                sending = ids.count
                missed = await store.setLitBrightness(next, in: devices)
                guard let newer = queued else { break }
                queued = nil
                next = newer
            }
            sending = nil
            held = nil
            report(missed, lit: targeted.union(store.litBrightness(in: devices)?.ids ?? []), for: failureSeconds)
            reseed += 1
        }
    }

    func report(_ missed: Int, lit ids: Set<String>, for seconds: Double) {
        clearFailure()
        guard missed > 0 else { return }
        failedIDs = ids
        failed = missed
        expiry = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { failed = 0 }
        }
    }

    private func clearFailure() {
        expiry?.cancel()
        failed = 0
    }

    func dragChanged(_ isDragging: Bool) {
        dragging = isDragging
        if isDragging { clearFailure() }
    }

    func litChanged(_ ids: [String]) {
        if failed > 0, !failedIDs.isSuperset(of: ids) { clearFailure() }
    }
}

struct HomeBrightnessBar: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject private var clock = DayPhaseClock.shared
    @ObservedObject private var model: HomeBrightnessModel
    let devices: [Device]

    @MainActor
    init(scope: String, devices: [Device]) {
        _model = ObservedObject(wrappedValue: HomeBrightnessModel.of(scope))
        self.devices = devices
    }

    var body: some View {
        if let look = MacTheme.look {
            let lit = store.litBrightness(in: devices)
            // The lights that failed usually leave the lit set: the bar stays to say so.
            let shown = lit ?? ((model.dragging || model.sending != nil || model.failed > 0) ? model.last : nil)
            Group {
                if let shown {
                    bar(shown, look: look)
                        .onChange(of: lit, initial: true) { _, new in
                            if let new { model.last = new }
                            model.litChanged(new?.ids ?? [])
                        }
                        .onDisappear { model.dragging = false }
                        .transition(.opacity.animation(.easeInOut(duration: look.litBar.fadeSeconds)))
                }
            }
        }
    }

    private func bar(_ shown: LitBrightness, look: MacGlowLook) -> some View {
        let metrics = look.litBar
        let columns = CGFloat(metrics.tileColumns)
        let width = columns * CGFloat(look.tile.width) + (columns - 1) * CGFloat(look.tile.spacing)
        let shape = RoundedRectangle(cornerRadius: look.tile.radius, style: .continuous)
        let count = shown.ids.count
        let glass = HomeSliderLook.glass(look, phase: clock.phase)
        return HStack(spacing: CGFloat(metrics.spacing)) {
            // No coloured well behind it: it is not a power button.
            Image(systemName: "sun.max.fill")
                .font(.system(size: TileMetrics.glyphSize, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: TileMetrics.iconSize, height: TileMetrics.iconSize)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CGFloat(metrics.textSpacing)) {
                Text("Brightness")
                    .font(.system(size: TileMetrics.nameSize, weight: .semibold))
                    .foregroundStyle(.primary)
                subtitle(count: count, look: look)
            }
            .lineLimit(1)
            .frame(width: CGFloat(metrics.wordsWidth), alignment: .leading)
            HomeLevelSlider(value: Double(model.held ?? shown.average),
                            range: Double(LitBrightness.range.lowerBound)...Double(LitBrightness.range.upperBound),
                            width: nil, label: "Brightness of lights that are on",
                            spokenValue: { "\(Int($0.rounded())) percent, \(lights(count))" },
                            reseed: model.reseed, dragChanged: { model.dragChanged($0) },
                            text: homePercent) { value in
                model.release(Int(value.rounded()), devices: devices, store: store,
                              failureSeconds: metrics.failureSeconds)
            }
            .environment(\.homeSliderLook, HomeSliderLook(track: glass.track, fill: DeviceKind.light.statusColour))
        }
        .padding(.leading, TileMetrics.horizontalPadding + TileMetrics.stripeGap)
        .padding(.trailing, TileMetrics.horizontalPadding)
        .padding(.vertical, TileMetrics.verticalPadding)
        .frame(width: width)
        .homeGlass(in: shape)
        .environment(\.colorScheme, clock.phase == .day ? .light : .dark)
        .help("Sets the lights that are on. Lights that are off stay off.")
    }

    @ViewBuilder
    private func subtitle(count: Int, look: MacGlowLook) -> some View {
        let size = TileMetrics.stateSize
        if let sending = model.sending {
            HStack(spacing: CGFloat(look.litBar.spinnerSpacing)) {
                ProgressView().controlSize(.mini)
                Text("Setting \(lights(sending))…")
            }
            .font(.system(size: size))
            .foregroundStyle(.homeGlassSubtext)
        } else if model.failed > 0 {
            Text("\(lights(model.failed)) didn't respond")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle((clock.phase == .day ? look.dangerText.light : look.dangerText.dark).color)
        } else {
            Text("\(lights(count)) on")
                .font(.system(size: size))
                .foregroundStyle(.homeGlassSubtext)
        }
    }

    private func lights(_ count: Int) -> String { "\(count) light\(count == 1 ? "" : "s")" }
}

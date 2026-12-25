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
    /// The lights of the newest write so far; it outlasts the write by a moment, or by the failure line.
    @Published private(set) var progress: LitProgress?
    @Published var dragging = false
    /// Bumped when the slider should follow the lights' average again.
    @Published private(set) var reseed = 0
    /// What was last shown, so the bar stays through a drag or a write that empties the lit set.
    var last: LitBrightness?
    /// The lights that were lit around the failed write: only another one counts as newly lit.
    private var failedIDs: Set<String> = []
    /// Takes the failure text, or the full progress row, down after its configured time.
    private var expiry: Task<Void, Never>?
    /// A level released while another was being sent; only the newest is kept.
    private var queued: Int?
    /// Keeps a quick write on screen for the shortest time; a newer level ends it at once.
    private var pause: Task<Void, Never>?

    func release(_ percent: Int, devices: [Device], store: DeviceStore, metrics: MacGlowLook.LitBar) {
        clearFailure()
        // The bar can outlast the lit set (it is saying who did not respond): nothing to set then.
        if sending == nil, store.litBrightness(in: devices) == nil {
            reseed += 1
            return
        }
        held = percent
        if sending != nil {
            queued = percent
            pause?.cancel()
            return
        }
        let count = store.litBrightness(in: devices)?.ids.count ?? 0
        sending = count
        progress = LitProgress(total: count)
        Task {
            var next = percent
            var missed = 0
            var targeted: Set<String> = []
            while true {
                let ids = store.litBrightness(in: devices)?.ids ?? []
                targeted = Set(ids)
                sending = ids.count
                progress = ids.isEmpty ? nil : LitProgress(total: ids.count)
                let started = Date()
                missed = await store.setLitBrightness(next, in: devices) { self.progress?.settle(responded: $0) }
                progress?.finish(failed: missed)
                // Shown for the shortest time or longer, unless a newer level is waiting.
                let left = metrics.progressMinSeconds - Date().timeIntervalSince(started)
                if queued == nil, !ids.isEmpty, left > 0 {
                    let wait = Task { _ = try? await Task.sleep(for: .seconds(left)) }
                    pause = wait
                    await wait.value
                    pause = nil
                }
                guard let newer = queued else { break }
                queued = nil
                next = newer
            }
            sending = nil
            held = nil
            report(missed, lit: targeted.union(store.litBrightness(in: devices)?.ids ?? []), metrics: metrics)
            reseed += 1
        }
    }

    /// The progress row stays with the failure line, or else for a moment.
    private func report(_ missed: Int, lit ids: Set<String>, metrics: MacGlowLook.LitBar) {
        expiry?.cancel()
        failedIDs = ids
        failed = missed
        let seconds = missed > 0 ? metrics.failureSeconds : metrics.progressHoldSeconds
        expiry = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { clearFailure() }
        }
    }

    private func clearFailure() {
        expiry?.cancel()
        failed = 0
        if sending == nil { progress = nil }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            let shown = lit ?? ((model.dragging || model.progress != nil || model.sending != nil || model.failed > 0) ? model.last : nil)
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
            HomeLevelSlider(value: (model.held ?? shown.average).map(Double.init),
                            range: Double(LitBrightness.range.lowerBound)...Double(LitBrightness.range.upperBound),
                            width: nil, label: "Brightness of lights that are on",
                            spokenValue: { value in
                                let shown = "\(Int(value.rounded())) percent, \(lights(count))"
                                return model.sending == nil ? shown : "\(shown), \(settingText)"
                            },
                            reseed: model.reseed, dragChanged: { model.dragChanged($0) },
                            text: homePercent) { value in
                model.release(Int(value.rounded()), devices: devices, store: store, metrics: metrics)
            }
            .environment(\.homeSliderLook, HomeSliderLook(track: glass.track, fill: DeviceKind.light.statusColour))
        }
        .padding(.leading, TileMetrics.horizontalPadding + TileMetrics.stripeGap)
        .padding(.trailing, TileMetrics.horizontalPadding)
        .padding(.vertical, TileMetrics.verticalPadding)
        .frame(width: width)
        .overlay(alignment: .bottom) { progressRow(look) }
        .homeGlass(in: shape)
        .environment(\.colorScheme, clock.phase == .day ? .light : .dark)
        .help("Sets the lights that are on. Lights that are off stay off.")
    }

    /// One segment per light along the bottom edge, inside the bar's own padding.
    private func progressRow(_ look: MacGlowLook) -> some View {
        ZStack {
            if let progress = model.progress {
                HomeSegmentProgress(total: progress.total, done: progress.responded, failed: progress.failed,
                                    metrics: look.sceneCard, danger: danger(look))
                    .transition(.opacity)
            }
        }
        .padding(.leading, TileMetrics.horizontalPadding + TileMetrics.stripeGap)
        .padding(.trailing, TileMetrics.horizontalPadding)
        .padding(.bottom, CGFloat(look.litBar.progressInset))
        .animation(reduceMotion ? nil : .easeInOut(duration: look.litBar.fadeSeconds), value: model.progress)
        .allowsHitTesting(false)
    }

    private func danger(_ look: MacGlowLook) -> Color {
        (clock.phase == .day ? look.dangerText.light : look.dangerText.dark).color
    }

    /// "3 of 10 lights done"; a single light has nothing to count.
    private var settingText: String {
        guard let progress = model.progress, progress.total > 1 else { return "Setting \(lights(model.sending ?? 0))…" }
        return "\(progress.done) of \(progress.total) lights done"
    }

    @ViewBuilder
    private func subtitle(count: Int, look: MacGlowLook) -> some View {
        let size = TileMetrics.stateSize
        if model.sending != nil {
            HStack(spacing: CGFloat(look.litBar.spinnerSpacing)) {
                ProgressView().controlSize(.mini)
                Text(settingText)
            }
            .font(.system(size: size).monospacedDigit())
            .foregroundStyle(.homeGlassSubtext)
        } else if model.failed > 0 {
            Text("\(lights(model.failed)) didn't respond")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(danger(look))
        } else {
            Text("\(lights(count)) on")
                .font(.system(size: size))
                .foregroundStyle(.homeGlassSubtext)
        }
    }

    private func lights(_ count: Int) -> String { "\(count) light\(count == 1 ? "" : "s")" }
}

/// The Mac's twin of iOS `GlowSegmentProgress`: a segment per item, `done` full from the leading edge,
/// `failed` red from the trailing edge, the rest faint; one plain bar when they do not fit.
struct HomeSegmentProgress: View {
    let total: Int
    let done: Int
    let failed: Int
    let metrics: MacGlowLook.SceneCard
    let danger: Color

    var body: some View {
        GeometryReader { space in
            if LitProgress.fitsSegments(total, width: space.size.width, spacing: metrics.progressSpacing,
                                        minimum: metrics.progressHeight) {
                HStack(spacing: CGFloat(metrics.progressSpacing)) {
                    ForEach(0..<total, id: \.self) { index in
                        RoundedRectangle(cornerRadius: metrics.progressRadius).fill(colour(index))
                    }
                }
            } else if total > 0 {
                let unit = space.size.width / CGFloat(total)
                HStack(spacing: 0) {
                    Color.primary.opacity(1).frame(width: unit * CGFloat(done))
                    Color.primary.opacity(metrics.progressRestOpacity)
                    danger.frame(width: unit * CGFloat(failed))
                }
                .clipShape(RoundedRectangle(cornerRadius: metrics.progressRadius))
            }
        }
        .frame(height: CGFloat(metrics.progressHeight))
        .accessibilityHidden(true)
    }

    private func colour(_ index: Int) -> Color {
        if index >= done, index >= total - failed { return danger }
        // Full is an opacity too: on glass a bare `.primary` fill is drawn faint, and fades through dark.
        return .primary.opacity(index < done ? 1 : metrics.progressRestOpacity)
    }
}

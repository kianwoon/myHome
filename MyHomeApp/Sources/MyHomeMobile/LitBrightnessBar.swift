import HomeReach
import SwiftUI

/// "Brightness" (docs/lit-lights-brightness/mockup.html): one slider over the lights that are on, for
/// the whole home (Home, under "On Now") or one room. The level goes out on release, to the lights
/// that are on then. It is hidden while none is on, but never during a drag or a send.
struct LitBrightnessBar: View {
    @ObservedObject var context: HomeContext
    /// Nil is the whole home.
    let roomID: String?
    let layout: HomeLayout

    /// The user's level while dragging, and after release until the lights report it; else nil.
    @State private var level: Double?
    @State private var dragging = false
    /// The number of lights the newest release is setting; nil when none is on its way.
    @State private var sending: Int?
    @State private var release = 0
    /// The newest release's failures, shown for a set time.
    @State private var failure: Failure?
    /// The released lights whose reading after a Bluetooth change is still to come.
    @State private var awaiting: [String] = []
    /// The lit lights last seen, for a drag, send or failure that outlasts them.
    @State private var lastCount = 0
    @State private var lastAverage = LitBrightness.range.lowerBound

    private struct Failure: Equatable {
        let release: Int
        let count: Int
        /// The lights known at the failure: one outside them is newly lit.
        let known: Set<String>
    }

    private var tile: GlowTheme.Metrics.Tile { GlowTheme.metrics.tile }
    private var m: GlowTheme.Metrics.LitBar { GlowTheme.metrics.litBrightness }
    private static let percentSpan = Double(LitBrightness.range.lowerBound)...Double(LitBrightness.range.upperBound)

    var body: some View {
        let lit = context.litBrightness(roomID: roomID)
        let visible = lit != nil || dragging || sending != nil || failure != nil
        let stillOld = !awaiting.isEmpty && context.awaitsBrightnessReading(awaiting)
        Group {
            if visible {
                card(lit)
                    .frame(maxWidth: m.maxWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                    .onChange(of: stillOld) { _, old in
                        guard !old, !awaiting.isEmpty else { return }
                        awaiting = []
                        if !dragging { level = nil }
                    }
                    .onChange(of: lit?.ids) { _, ids in
                        if let failure, let ids, !failure.known.isSuperset(of: ids) { self.failure = nil }
                    }
                    .task(id: failure) {
                        guard failure != nil else { return }
                        do { try await Task.sleep(for: .seconds(m.failureShownSeconds)) } catch { return }
                        failure = nil
                    }
                    .onDisappear {
                        guard sending == nil else { return }
                        level = nil
                        awaiting = []
                    }
            }
        }
        .stateMotion(value: visible)
    }

    private func card(_ lit: LitBrightness?) -> some View {
        let shown = level ?? Double(lit?.average ?? lastAverage)
        let count = lit?.ids.count ?? lastCount
        let problem = failure?.count
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: tile.contentSpacing) {
                symbol
                words(count: count, problem: problem)
                slider(shown).frame(minWidth: m.sliderMinWidth, idealWidth: m.sliderMinWidth)
                percent(shown)
            }
            VStack(spacing: tile.contentSpacing) {
                HStack(spacing: tile.contentSpacing) {
                    symbol
                    words(count: count, problem: problem)
                    Spacer(minLength: 0)
                    percent(shown)
                }
                slider(shown)
            }
        }
        .padding(.leading, tile.horizontalPadding + tile.stripeGap)
        .padding(.trailing, tile.horizontalPadding)
        .padding(.vertical, tile.verticalPadding)
        .frame(maxWidth: .infinity)
        .glowMinHeight(tile.minHeight)
        .glowGlass(in: RoundedRectangle(cornerRadius: tile.radius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("litBrightness.a11y.label"))
        .accessibilityValue(Text(spokenValue(shown, count: count, problem: problem)))
        .accessibilityAdjustableAction { direction in
            let step = Double(layout.briturnHapticStepPercent)
            let moved = shown + (direction == .increment ? step : -step)
            level = min(max(moved, Self.percentSpan.lowerBound), Self.percentSpan.upperBound)
            send()
        }
        // The lights now report what was asked for: follow them again.
        .onChange(of: lit) { _, now in
            if let now { (lastCount, lastAverage) = (now.ids.count, now.average) }
            guard !dragging, sending == nil, let level, let now, now.average == Int(level.rounded()) else { return }
            self.level = nil
        }
        .onAppear { (lastCount, lastAverage) = (lit?.ids.count ?? lastCount, lit?.average ?? lastAverage) }
    }

    private var symbol: some View {
        Image(systemName: m.symbol)
            .font(GlowTheme.font(tile.glyphSize))
            .foregroundStyle(.primary)
            .glowSquare(tile.iconSize)
    }

    /// The title over the lit count. Every line it can show is laid out, hidden, so the slider keeps
    /// its width while the words change.
    private func words(count: Int, problem: Int?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("litBrightness.title")
                .font(GlowTheme.font(tile.nameSize, .semibold))
                .foregroundStyle(.primary)
            ZStack(alignment: .leading) {
                Group {
                    onLine(count)
                    settingLine(sending ?? count)
                    failedLine(count)
                }
                .hidden()
                if let sending {
                    settingLine(sending)
                } else if let problem {
                    failedLine(problem)
                } else {
                    onLine(count)
                }
            }
        }
        .lineLimit(1)
    }

    private func onLine(_ count: Int) -> some View {
        Text("litBrightness.on \(count)")
            .font(GlowTheme.font(tile.stateSize, .regular))
            .foregroundStyle(.glassSubtext)
    }

    private func settingLine(_ count: Int) -> some View {
        HStack(spacing: tile.pillSpacing) {
            ProgressView().controlSize(.mini)
            Text("litBrightness.setting \(count)")
        }
        .font(GlowTheme.font(tile.stateSize, .regular))
        .foregroundStyle(.glassSubtext)
    }

    /// The tile's problem style.
    private func failedLine(_ count: Int) -> some View {
        Text("litBrightness.failed \(count)")
            .font(GlowTheme.font(tile.stateSize, .semibold))
            .foregroundStyle(Color.glow(.dangerText))
    }

    /// The percent, in the room the widest one needs.
    private func percent(_ shown: Double) -> some View {
        ZStack(alignment: .trailing) {
            percentText(Self.percentSpan.upperBound).hidden()
            percentText(shown)
        }
        .font(GlowTheme.font(tile.nameSize, .semibold))
        .monospacedDigit()
        .foregroundStyle(.primary)
    }

    private func percentText(_ value: Double) -> Text {
        Text(value / Self.percentSpan.upperBound, format: .percent.precision(.fractionLength(0)))
    }

    private func slider(_ shown: Double) -> some View {
        GlowSlider(value: Binding(get: { shown }, set: { level = $0 }), range: Self.percentSpan,
                   label: "litBrightness.title", step: layout.briturnHapticStepPercent,
                   onBegin: {
                       dragging = true
                       failure = nil
                       awaiting = []
                   },
                   onEnd: {
                       dragging = false
                       send()
                   },
                   look: GlowSlider.Look(fill: lightColour, trackOpacity: m.trackOpacity),
                   onCancel: {
                       dragging = false
                       level = nil
                   })
    }

    /// The status colour of the light type.
    private var lightColour: Color {
        let type = m.lightCategories.lazy.compactMap { layout.categoryTypes?[$0] }.first
        return GlowTheme.typeColour(type, in: layout.typeColours)
    }

    private func spokenValue(_ shown: Double, count: Int, problem: Int?) -> String {
        let percent = String(localized: "litBrightness.a11y.percent \(Int(shown.rounded()))")
        let lights = String(localized: "rooms.contents.lights \(count)")
        let value = String(localized: "rooms.contents.join \(percent) \(lights)")
        let status: String
        if let sending {
            status = String(localized: "litBrightness.setting \(sending)")
        } else if let problem {
            status = String(localized: "litBrightness.failed \(problem)")
        } else {
            return value
        }
        return String(localized: "rooms.contents.join \(value) \(status)")
    }

    /// Sends the released level to the lights on now. The thumb stays at it until the read-back
    /// hold-off, counted from the end of the send, is over and the lights are read once; a light that
    /// read misses keeps it there until it is heard. When every light failed it returns at once.
    private func send() {
        guard let level, let lit = context.litBrightness(roomID: roomID) else {
            self.level = nil
            return
        }
        release += 1
        let mine = release
        sending = lit.ids.count
        failure = nil
        awaiting = []
        Task {
            let failed = await context.setLitBrightness(Int(level.rounded()), ids: lit.ids)
            guard mine == release else { return }
            sending = nil
            if failed > 0 {
                let now = context.litBrightness(roomID: roomID)?.ids ?? []
                failure = Failure(release: mine, count: failed, known: Set(lit.ids).union(now))
            }
            if failed < lit.ids.count {
                try? await Task.sleep(for: .seconds(context.briturn.readbackHoldOff))
                guard mine == release else { return }
                await context.readBackBrightness(lit.ids)
                guard mine == release else { return }
                if context.awaitsBrightnessReading(lit.ids) {
                    awaiting = lit.ids
                    return
                }
            }
            if !dragging { self.level = nil }
        }
    }
}

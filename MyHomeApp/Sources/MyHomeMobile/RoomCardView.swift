import BriturnCloud
import SwiftUI

/// One dot per device or light of a set, and how many are on. It counts exactly what
/// `HomeContext.counts` counts (a Tuya device or speaker with a known state, every light of a
/// group), so the dots and "N of M on" always agree.
struct DeviceDots: Equatable {
    enum Dot: Equatable {
        /// A lit light, in the colour it really shows.
        case light(BriturnRGB)
        /// Something else that is on: the neutral on look.
        case on
        case off
    }

    var dots: [Dot] = []

    var total: Int { dots.count }
    var on: Int { dots.filter { $0 != .off }.count }

    /// The colour of the first lit light, for the card's glow; nil when none is lit.
    var halo: BriturnRGB? {
        for dot in dots { if case .light(let colour) = dot { return colour } }
        return nil
    }

    /// "All off", "2 of 5 on", or nothing for a set with no switchable device.
    var summary: String? {
        if total == 0 { return nil }
        return on == 0 ? String(localized: "rooms.allOff") : HomeText.onOf(on, total)
    }
}

extension HomeContext {
    func deviceDots(_ items: [HomeItem]) -> DeviceDots {
        var result = DeviceDots()
        for item in items {
            switch item {
            case .device, .speaker, .cast:
                if let state = isOn(item) { result.dots.append(state ? .on : .off) }
            case .lights(let group):
                for row in group.rows {
                    if row.isOn == true {
                        result.dots.append(LightTint.rgb(row).map(DeviceDots.Dot.light) ?? .on)
                    } else {
                        result.dots.append(.off)
                    }
                }
            }
        }
        return result
    }
}

/// The look of a room or type card (docs/glow-mockup/Rooms.dc.html): a row of dots, one per device
/// (a lit light in its own colour with a glow), the name and "N of M on". With something on, the
/// card is a little lighter and the first lit light's colour glows in from its top-right corner.
/// Only a label: the caller wraps it in a link.
struct RoomCardLook: View {
    let name: Text
    let dots: DeviceDots

    private var m: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.cardRadius) }
    private var lit: Bool { dots.on > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            dotRows
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                name
                    .font(GlowTheme.font(m.nameSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let summary = dots.summary {
                    Text(summary)
                        .font(GlowTheme.font(m.summarySize, .semibold))
                        .foregroundStyle(Color.glow(lit ? .onFill : .textMuted))
                }
            }
        }
        .padding(m.cardPadding)
        .frame(maxWidth: .infinity, minHeight: m.cardHeight, maxHeight: m.cardHeight, alignment: .topLeading)
        .background {
            ZStack(alignment: .topTrailing) {
                Color.glow(lit ? .cardOn : .surface)
                halo
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color.glow(lit ? .cardOnBorder : .border), lineWidth: m.borderWidth))
        .contentShape(shape)
        .stateMotion(value: dots)
    }

    /// The glow: a blurred ellipse that starts above and outside the card's top-right corner.
    private var halo: some View {
        Ellipse()
            .fill(dots.halo?.swiftUI ?? .clear)
            .frame(width: m.haloWidth, height: m.haloHeight)
            .blur(radius: m.haloBlur)
            .opacity(dots.halo == nil ? 0 : m.haloOpacity)
            .offset(x: m.haloOffsetX, y: m.haloOffsetY)
            .accessibilityHidden(true)
    }

    /// The dots, wrapped at the configured width.
    private var dotRows: some View {
        let perRow = max(1, Int((m.dotsMaxWidth + m.dotSpacing) / (m.dotSize + m.dotSpacing)))
        let rows = stride(from: 0, to: dots.dots.count, by: perRow).map { Array(dots.dots[$0..<min($0 + perRow, dots.dots.count)]) }
        return VStack(alignment: .leading, spacing: m.dotSpacing) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: m.dotSpacing) {
                    ForEach(rows[row].indices, id: \.self) { dot in
                        dotView(rows[row][dot])
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func dotView(_ dot: DeviceDots.Dot) -> some View {
        switch dot {
        case .light(let colour):
            Circle().fill(colour.swiftUI)
                .frame(width: m.dotSize, height: m.dotSize)
                .shadow(color: colour.swiftUI, radius: GlowTheme.radius(forBlur: m.dotGlowBlur))
        case .on:
            Circle().fill(Color.glow(.onFill)).frame(width: m.dotSize, height: m.dotSize)
        case .off:
            Circle().fill(Color.glow(.segmentOff)).frame(width: m.dotSize, height: m.dotSize)
        }
    }
}

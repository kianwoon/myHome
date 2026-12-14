import SwiftUI

/// The iPad Home's "On now" card (docs/glow-mockup/iPadHome.dc.html): a list of what is on, each
/// with its icon (a lit light in its real colour, with a glow), its room and a switch that turns
/// it off, and the "Turn all off" pill (which asks first). With nothing on it says so.
struct PadOnNowPanel: View {
    @ObservedObject var context: HomeContext
    let layout: HomeLayout
    @State private var confirmAllOff = false

    private var m: GlowTheme.Metrics.Pad.OnNow { GlowTheme.metrics.pad.onNow }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        let items = context.onNowItems
        let rooms = context.rooms
        VStack(alignment: .leading, spacing: m.spacing) {
            HStack {
                Text("home.onNow")
                    .font(GlowTheme.font(GlowTheme.metrics.pad.home.sectionTitleSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                allOffPill(disabled: items.isEmpty || items.allSatisfy { context.isBusy($0) })
            }
            .padding(.bottom, m.titleBottomSpacing)
            if items.isEmpty {
                Text("home.onNow.empty")
                    .font(GlowTheme.font(m.detailSize, .regular))
                    .foregroundStyle(Color.glow(.textMuted))
                    .frame(maxWidth: .infinity, minHeight: m.rowHeight, alignment: .leading)
            }
            ForEach(items) { item in
                OnNowRow(context: context, item: item, layout: layout, metrics: m.row, detail: detail(item, rooms: rooms))
            }
        }
        .padding(m.padding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.glow(.panel), in: shape)
        .overlay(shape.strokeBorder(Color.glow(.panelBorder), lineWidth: GlowTheme.metrics.pad.rooms.borderWidth))
        .confirmationDialog("home.allOff.confirm", isPresented: $confirmAllOff, titleVisibility: .visible) {
            Button("home.allOff", role: .destructive) {
                let items = context.onNowItems
                Task { for item in items { await context.setOn(item, false) } }
            }
        }
    }

    private func allOffPill(disabled: Bool) -> some View {
        Button { confirmAllOff = true } label: {
            Text("home.allOff")
                .font(GlowTheme.font(m.pillSize, .heavy))
                .foregroundStyle(Color.glow(.dangerText))
                .padding(.horizontal, m.pillHorizontalPadding)
                .frame(height: m.pillHeight)
                .background(Color.glow(.dangerFill), in: Capsule())
                .opacity(disabled ? GlowTheme.metrics.allOff.disabledOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    /// "Living room · Warm white 70%": the room, a lit light's colour and level, and for a group
    /// how many of its lights are on.
    private func detail(_ item: HomeItem, rooms: [HomeRoom]) -> String? {
        var parts = [String]()
        if let room = rooms.first(where: { $0.items.contains { $0.key == item.key } })?.displayName, room != item.title {
            parts.append(room)
        }
        if let name = context.lightColourName(item) {
            if let level = context.lightBrightness(item) {
                parts.append("\(name) \(level.formatted(.percent.precision(.fractionLength(0))))")
            } else {
                parts.append(name)
            }
        }
        if case .lights(let group) = item, group.rows.count > 1 { parts.append(group.summary) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The iPad Home's voice card: the pale orb and "Hold to talk"; tapping it opens the Voice section,
/// where the microphone really is held.
struct PadVoiceCard: View {
    let onOpen: () -> Void

    private var m: GlowTheme.Metrics.Pad.Voice { GlowTheme.metrics.pad.voice }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: m.radius) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: m.spacing) {
                orb
                Text("voice.mic")
                    .font(GlowTheme.font(m.titleSize, .heavy))
                    .foregroundStyle(Color.glow(.text))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(m.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.glow(.panel), in: shape)
            .overlay(shape.strokeBorder(Color.glow(.panelBorder), lineWidth: GlowTheme.metrics.pad.rooms.borderWidth))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private var orb: some View {
        Circle()
            .fill(VoiceOrb.sphereGradient(size: m.orb))
            .frame(width: m.orb, height: m.orb)
            .background {
                // The soft white light under the sphere (a CSS shadow with a negative spread).
                Circle()
                    .fill(Color.glow(.paper).opacity(m.shadowOpacity))
                    .padding(-m.shadowSpread)
                    .blur(radius: GlowTheme.radius(forBlur: m.shadowBlur))
                    .offset(y: m.shadowOffsetY)
            }
            .overlay {
                Image(systemName: "mic")
                    .font(.system(size: m.glyph, weight: .semibold))
                    .foregroundStyle(Color.glow(.onText))
            }
            .accessibilityHidden(true)
    }
}

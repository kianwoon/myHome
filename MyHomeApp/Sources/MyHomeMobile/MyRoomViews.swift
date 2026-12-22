import SwiftUI

/// The "My Room" button on the Home screen: a glass capsule with a pin and its name; while the
/// scan runs it shows a small spinner and "Finding your room…" in place (no full-screen state).
struct MyRoomButton: View {
    @ObservedObject var model: MyRoomModel
    let action: () -> Void

    private var m: GlowTheme.Metrics.MyRoom { GlowTheme.metrics.myRoom }

    var body: some View {
        Button(action: action) {
            HStack(spacing: m.buttonSpacing) {
                if model.finding {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: m.symbol)
                        .font(GlowTheme.font(m.glyphSize, .semibold))
                        .accessibilityHidden(true)
                }
                Text(model.finding ? LocalizedStringKey("myRoom.finding") : LocalizedStringKey("myRoom.button"))
                    .font(GlowTheme.font(m.textSize, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .opacity(model.finding ? GlowTheme.metrics.controls.disabledOpacity : 1)
            .padding(.horizontal, m.horizontalPadding)
            .glowMinHeight(GlowTheme.metrics.phone.capsuleHeight)
            .glowGlass(in: Capsule(), interactive: !model.finding)
            .contentShape(Capsule())
        }
        .buttonStyle(GlassLabelButtonStyle())
        .disabled(model.finding)
    }
}

/// The iPad sidebar's "My Room" row, drawn like a section row (never the chosen one).
struct MyRoomSidebarRow: View {
    @ObservedObject var model: MyRoomModel
    let action: () -> Void

    private var m: GlowTheme.Metrics.Pad.Sidebar { GlowTheme.metrics.pad.sidebar }

    var body: some View {
        Button(action: action) {
            HStack(spacing: m.rowSpacing) {
                Group {
                    if model.finding {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: GlowTheme.metrics.myRoom.symbol)
                            .font(GlowTheme.font(m.rowGlyph, .semibold))
                    }
                }
                .glowSquare(m.rowGlyph)
                .accessibilityHidden(true)
                Text(model.finding ? LocalizedStringKey("myRoom.finding") : LocalizedStringKey("myRoom.button"))
                    .font(GlowTheme.font(m.rowSize, .bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, m.rowHorizontalPadding)
            .glowMinHeight(m.rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: m.rowRadius))
        }
        .buttonStyle(.plain)
        .disabled(model.finding)
    }
}

/// The short inline message under the header when My Room heard nothing, or Bluetooth is off or not
/// allowed (then with a button to the system Settings). Gone by itself after a few seconds.
struct MyRoomNotice: View {
    @ObservedObject var model: MyRoomModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let notice = model.notice {
            let hint = GlowTheme.metrics.hint
            VStack(alignment: .leading, spacing: hint.spacing) {
                HStack(spacing: hint.spacing) {
                    Image(systemName: GlowTheme.metrics.myRoom.symbol)
                        .font(GlowTheme.font(hint.glyphSize))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    Text(notice == .nothingHeard ? LocalizedStringKey("myRoom.none") : LocalizedStringKey("myRoom.bluetooth"))
                        .font(GlowTheme.font(hint.textSize, .regular))
                        .foregroundStyle(.glassSubtext)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if notice == .bluetoothUnavailable {
                    Button("voice.error.systemSettings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .font(GlowTheme.font(hint.textSize, .semibold))
                    .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, hint.horizontalPadding)
            .padding(.vertical, hint.verticalPadding)
            .glowGlass(in: RoundedRectangle(cornerRadius: hint.radius))
        }
    }
}

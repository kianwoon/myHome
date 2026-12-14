import SwiftUI

/// Masks an email for display: first character, an ellipsis, then the domain
/// (same shape as BriturnCloud's masked email).
enum EmailMask {
    static func masked(_ email: String) -> String {
        let parts = email.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2, let first = parts[0].first else { return email.isEmpty ? "" : "\u{2026}" }
        return "\(first)\u{2026}@\(parts[1])"
    }
}

/// One cloud account on the accounts screen: what it controls, whether it is
/// connected, and the connect (pushes `destination`) or sign-out action.
struct AccountCard<Destination: View>: View {
    enum Status {
        case notConnected
        case unavailable
        case account(String)
    }

    let symbol: String
    /// The icon's colour (the service's `typeColours` colour), on a near-white circle.
    let tint: Color
    let name: LocalizedStringKey
    let controls: LocalizedStringKey
    let status: Status
    let onSignOut: (() -> Void)?
    @ViewBuilder let destination: () -> Destination

    private var m: GlowTheme.Metrics.Accounts { GlowTheme.metrics.accounts }
    private var rooms: GlowTheme.Metrics.Rooms { GlowTheme.metrics.rooms }
    private var paper: Color { Color.glow(.paper) }
    private var subtext: Color { paper.opacity(GlowTheme.metrics.glass.subtextOpacity) }

    var body: some View {
        VStack(alignment: .leading, spacing: m.cardSpacing) {
            HStack(spacing: m.cardSpacing) {
                Image(systemName: symbol)
                    .font(.system(size: m.glyphSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: m.iconSize, height: m.iconSize)
                    .background(paper.opacity(GlowTheme.metrics.tile.onFillOpacity), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(GlowTheme.font(rooms.nameSize, .bold)).foregroundStyle(paper)
                    Text(controls).font(GlowTheme.font(rooms.contentsSize, .regular)).foregroundStyle(subtext)
                }
                Spacer(minLength: 0)
            }
            statusLine
            action
        }
        .padding(rooms.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glowGlass(in: RoundedRectangle(cornerRadius: rooms.cardRadius))
    }

    @ViewBuilder private var statusLine: some View {
        let font = GlowTheme.font(rooms.contentsSize, .regular)
        switch status {
        case .notConnected:
            Text("accounts.status.notConnected").font(font).foregroundStyle(subtext)
        case .unavailable:
            Text("accounts.status.unavailable").font(font).foregroundStyle(Color.glow(.dangerText))
        case .account(let masked):
            Label { Text(verbatim: masked) } icon: { Image(systemName: "checkmark.circle.fill") }
                .font(font)
                .foregroundStyle(paper)
        }
    }

    @ViewBuilder private var action: some View {
        if let onSignOut = onSignOut {
            Button(action: onSignOut) { capsule("accounts.signOut", lit: false) }
                .buttonStyle(.plain)
        } else if case .unavailable = status {
            EmptyView()
        } else {
            NavigationLink(destination: destination) { capsule("accounts.connect", lit: true) }
                .buttonStyle(.plain)
        }
    }

    /// A full-width capsule: near-white with black text for the main action (as a lit tile), glass
    /// with white text otherwise.
    @ViewBuilder private func capsule(_ title: LocalizedStringKey, lit: Bool) -> some View {
        let label = Text(title)
            .font(GlowTheme.font(m.buttonTextSize, .semibold))
            .foregroundStyle(lit ? Color.glow(.ink) : paper)
            .frame(maxWidth: .infinity, minHeight: m.buttonHeight)
        if lit {
            label.background(paper.opacity(GlowTheme.metrics.tile.onFillOpacity), in: Capsule()).contentShape(Capsule())
        } else {
            label.glowGlass(in: Capsule(), interactive: true).contentShape(Capsule())
        }
    }
}

import SwiftUI

/// Welcome screen on first launch and the "Accounts" screen from Home: one
/// card per cloud account, each with its own connect / sign-out. `onDone` is
/// set only when at least one account is connected (shows a Done button).
struct AccountsView: View {
    @ObservedObject var session: SessionModel
    @ObservedObject var briturn: BriturnModel
    /// The assistant's model settings; nil when the app config has none.
    let models: ModelSettingsStore?
    /// The device-to-device sync; nil when the app config names no sync file (the row is hidden).
    let sync: HomeSyncEngine?
    let onDone: (() -> Void)?
    @State private var showWallpaper = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: GlowTheme.metrics.accounts.spacing) {
                    header
                    tuyaCard
                    briturnCard
                    if let models = models {
                        NavigationLink {
                            ModelSettingsView(store: models, standalone: false)
                        } label: {
                            modelRow
                        }
                        .buttonStyle(.plain)
                    }
                    if let sync = sync {
                        NavigationLink {
                            SyncSettingsView(engine: sync)
                        } label: {
                            glassRow("accounts.sync", symbol: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.plain)
                    }
                    wallpaperRow
                    Text("accounts.privacy")
                        .font(GlowTheme.font(GlowTheme.metrics.rooms.contentsSize, .regular))
                        .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, GlowTheme.metrics.screen.sidePadding)
                .padding(.vertical, GlowTheme.metrics.screen.sectionSpacing)
                // On iPad the cards would stretch edge to edge: cap and centre them.
                .frame(maxWidth: session.settings?.home.formMaxWidth.map { CGFloat($0) } ?? .infinity)
                .frame(maxWidth: .infinity)
            }
            .glowScreen()
            .sheet(isPresented: $showWallpaper) { WallpaperSheet() }
            .navigationTitle("accounts.nav.title")
            // The bar sits on the wallpaper: white in both appearances.
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(onDone == nil ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                if let onDone = onDone {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("accounts.done", action: onDone)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: GlowTheme.metrics.phone.summarySpacing) {
            Text("accounts.title")
                .font(GlowTheme.font(GlowTheme.metrics.phone.titleSize, .bold))
                .wallpaperText()
                .accessibilityAddTraits(.isHeader)
            Text("accounts.purpose")
                .font(GlowTheme.font(GlowTheme.metrics.phone.summarySize, .medium))
                .wallpaperText(GlowTheme.metrics.phone.summaryOpacity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, GlowTheme.metrics.accounts.titleTopPadding)
    }

    /// The "Assistant model" row: a glass row with a chevron.
    private var modelRow: some View { glassRow("accounts.model", symbol: "cpu") }

    /// The "Wallpaper" row: opens the wallpaper sheet.
    private var wallpaperRow: some View {
        Button { showWallpaper = true } label: { glassRow("wallpaper.title", symbol: "photo") }
            .buttonStyle(.plain)
    }

    /// A glass row with a symbol, a title and a chevron.
    private func glassRow(_ title: LocalizedStringKey, symbol: String) -> some View {
        let rooms = GlowTheme.metrics.rooms
        return HStack {
            Label(title, systemImage: symbol)
                .font(GlowTheme.font(rooms.nameSize, .semibold))
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(GlowTheme.font(rooms.contentsSize, .semibold))
        }
        .padding(rooms.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glowGlass(in: RoundedRectangle(cornerRadius: rooms.cardRadius), interactive: true)
    }

    /// A service's icon colour: the `typeColours` entry the theme names for it.
    private func colour(_ type: String) -> Color {
        GlowTheme.onPaper(GlowTheme.typeColour(type, in: session.settings?.home.typeColours))
    }

    private var tuyaCard: some View {
        let connected = isTuyaConnected
        return AccountCard(
            symbol: "fan.fill", tint: colour(GlowTheme.metrics.accounts.tuyaColourType), name: "accounts.tuya.name", controls: "accounts.tuya.controls",
            status: connected ? .account(EmailMask.masked(session.knownEmail)) : .notConnected,
            onSignOut: connected ? { session.signOut() } : nil
        ) {
            SignInView(session: session)
        }
    }

    private var briturnCard: some View {
        let status: AccountCard<BriturnSignInView>.Status
        var onSignOut: (() -> Void)?
        switch briturn.phase {
        case .signedIn(let masked):
            status = .account(masked)
            onSignOut = { Task { await briturn.signOut() } }
        case .unavailable:
            status = .unavailable
        case .restoring, .signedOut:
            status = .notConnected
        }
        return AccountCard(
            symbol: "lightbulb.fill", tint: colour(GlowTheme.metrics.accounts.briturnColourType), name: "accounts.briturn.name", controls: "accounts.briturn.controls",
            status: status, onSignOut: onSignOut
        ) {
            BriturnSignInView(model: briturn)
        }
    }

    private var isTuyaConnected: Bool {
        if case .signedIn = session.phase { return true }
        return false
    }
}

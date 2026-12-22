import SwiftUI
import UIKit

/// What the user said (docs/ios27-option-a/VoiceOptionA.dc.html): a glass bubble on the right, its
/// corner squared at the bottom right. The assistant's reply is plain wallpaper text (`VoiceReply`).
private struct VoiceBubble: View {
    let text: String
    /// Dimmed text for words still being recognized.
    var provisional = false

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: m.bubbleRadius, bottomLeadingRadius: m.bubbleRadius,
                               bottomTrailingRadius: m.bubbleTail, topTrailingRadius: m.bubbleRadius)
    }

    var body: some View {
        Text(text)
            .font(GlowTheme.font(m.textSize, .regular))
            .foregroundStyle(provisional ? Color.glassSubtext : Color.primary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, m.bubbleHorizontalPadding)
            .padding(.vertical, m.bubbleVerticalPadding)
            .glowGlass(in: shape)
            .frame(maxWidth: m.userMaxWidth, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// One exchange: what was asked, the short answer as plain text on the wallpaper, the tiles of the
/// devices the request changed (as they are now) and (folded) what the tools reported.
struct VoiceTurnView: View {
    let turn: VoiceTurn
    let context: HomeContext
    let layout: HomeLayout?

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    /// The tiles to show: the items the request wrote to that still exist, at most the configured number.
    private var items: [HomeItem] {
        turn.itemKeys.prefix(m.maxTiles).compactMap { context.item(key: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: m.bubbleSpacing) {
            VoiceBubble(text: turn.request)
            if let reply = turn.reply {
                VStack(alignment: .leading, spacing: m.bubbleSpacing) {
                    Text(reply)
                        .font(GlowTheme.font(m.textSize, .regular))
                        .wallpaperText()
                        .multilineTextAlignment(.leading)
                    if let layout, !items.isEmpty {
                        GlassEffectContainer {
                            VStack(alignment: .leading, spacing: m.bubbleSpacing) {
                                ForEach(items) { item in
                                    ItemTile(context: context, item: item, layout: layout).frame(width: m.tileWidth)
                                }
                            }
                        }
                    }
                    if let detail = turn.detail, detail != reply {
                        DisclosureGroup {
                            Text(detail)
                                .font(GlowTheme.font(m.detailSize, design: .monospaced))
                                .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text("voice.details")
                                .font(GlowTheme.font(m.detailSize, .bold))
                                .wallpaperText(GlowTheme.metrics.glass.subtextOpacity)
                        }
                        .tint(Color.glow(.paper))
                        .padding(.horizontal, m.bubbleHorizontalPadding)
                    }
                }
                .frame(maxWidth: m.replyMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The words recognized so far while the mic is held.
struct LiveTranscript: View {
    @ObservedObject var listener: SpeechListener

    var body: some View {
        if listener.isListening {
            VoiceBubble(text: listener.transcript.isEmpty ? String(localized: "voice.listening") : listener.transcript,
                        provisional: true)
        }
    }
}

/// An error with the button that fixes it: model settings, or the iOS Settings app for permissions.
/// A status look: the danger fill and text, never a neutral surface.
struct IssueBanner: View {
    let issue: VoiceIssue
    let onModelSettings: () -> Void
    @Environment(\.openURL) private var openURL

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    var body: some View {
        VStack(alignment: .leading, spacing: m.bubbleVerticalPadding) {
            Text(issue.text)
                .font(GlowTheme.font(m.detailSize, .semibold))
                .foregroundStyle(Color.glow(.dangerText))
            if issue.needsModelSettings {
                actionButton("voice.error.modelSettings", action: onModelSettings)
            }
            if issue.needsSystemSettings {
                actionButton("voice.error.systemSettings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        }
        .padding(.horizontal, m.bubbleHorizontalPadding)
        .padding(.vertical, m.bubbleVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.glow(.dangerFill), in: RoundedRectangle(cornerRadius: m.bubbleRadius))
    }

    private func actionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(GlowTheme.font(m.detailSize, .heavy))
                .foregroundStyle(Color.glow(.dangerText))
                .padding(.horizontal, m.bubbleHorizontalPadding)
                .frame(height: GlowTheme.metrics.tile.pillHeight)
                .overlay(Capsule().strokeBorder(Color.glow(.dangerText), lineWidth: m.bubbleBorder))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

import SwiftUI
import UIKit

/// A chat bubble (docs/glow-mockup/Voice.dc.html): the user's on the right in a raised fill with its
/// corner squared at the bottom right; the answer on the left on a surface with an outline and its
/// corner squared at the bottom left.
private struct VoiceBubble: View {
    let text: String
    let isUser: Bool
    /// Dimmed text for words still being recognized.
    var provisional = false

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: m.bubbleRadius,
                               bottomLeadingRadius: isUser ? m.bubbleRadius : m.bubbleTail,
                               bottomTrailingRadius: isUser ? m.bubbleTail : m.bubbleRadius,
                               topTrailingRadius: m.bubbleRadius)
    }

    var body: some View {
        Text(text)
            .font(GlowTheme.font(m.textSize, .regular))
            .foregroundStyle(Color.glow(provisional ? .textMuted : .text))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, m.bubbleHorizontalPadding)
            .padding(.vertical, m.bubbleVerticalPadding)
            .background(Color.glow(isUser ? .bubble : .surface), in: shape)
            .overlay {
                if !isUser { shape.strokeBorder(Color.glow(.border), lineWidth: m.bubbleBorder) }
            }
            .frame(maxWidth: isUser ? m.userMaxWidth : m.replyMaxWidth, alignment: isUser ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }
}

/// One exchange: what was asked, the short answer and (folded) what the tools reported.
struct VoiceTurnView: View {
    let turn: VoiceTurn

    private var m: GlowTheme.Metrics.Voice { GlowTheme.metrics.voice }

    var body: some View {
        VStack(alignment: .leading, spacing: m.bubbleSpacing) {
            VoiceBubble(text: turn.request, isUser: true)
            if let reply = turn.reply {
                VStack(alignment: .leading, spacing: m.bubbleSpacing) {
                    VoiceBubble(text: reply, isUser: false)
                    if let detail = turn.detail, detail != reply {
                        DisclosureGroup {
                            Text(detail)
                                .font(.system(size: m.detailSize, design: .monospaced))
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
                        isUser: true, provisional: true)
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

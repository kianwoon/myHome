import SwiftUI
import UIKit

/// One exchange: what was asked, the short answer and (folded) what the tools reported.
struct VoiceTurnView: View {
    let turn: VoiceTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(turn.request)
                .padding(10)
                .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
            if let reply = turn.reply {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reply)
                    if let detail = turn.detail, detail != reply {
                        DisclosureGroup("voice.details") {
                            Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.footnote)
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

/// The words recognized so far while the mic is held.
struct LiveTranscript: View {
    @ObservedObject var listener: SpeechListener

    var body: some View {
        if listener.isListening {
            Text(listener.transcript.isEmpty ? String(localized: "voice.listening") : listener.transcript)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// An error with the button that fixes it: model settings, or the iOS Settings app for permissions.
struct IssueBanner: View {
    let issue: VoiceIssue
    let onModelSettings: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(issue.text).font(.callout)
            if issue.needsModelSettings {
                Button("voice.error.modelSettings", action: onModelSettings).buttonStyle(.bordered)
            }
            if issue.needsSystemSettings {
                Button("voice.error.systemSettings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

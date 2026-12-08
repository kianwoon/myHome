import SwiftUI

/// Empty stand-in for the Voice tab; the real voice screen replaces this view.
struct VoiceTabPlaceholder: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("voice.comingSoon", systemImage: "mic")
            }
            .navigationTitle("voice.title")
        }
    }
}

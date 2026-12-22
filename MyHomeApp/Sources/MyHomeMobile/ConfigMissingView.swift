import SwiftUI

struct ConfigMissingView: View {
    let failure: AppConfig.Failure

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
            Text("Config missing")
                .font(.title2.bold())
            Text(detail)
                .multilineTextAlignment(.center)
                .foregroundStyle(.glassSubtext)
        }
        .padding()
    }

    private var detail: String {
        switch failure {
        case .missing:
            return "\(AppConfig.fileName) is not bundled with this build. Create it with scripts/make-ios-config.py and rebuild."
        case .invalid(let code):
            return "\(AppConfig.fileName) is invalid (\(code)). Fix it with scripts/make-ios-config.py and rebuild."
        }
    }
}

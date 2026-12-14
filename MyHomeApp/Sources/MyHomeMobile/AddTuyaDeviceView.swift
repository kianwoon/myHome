import SwiftUI
import TuyaBLE
import UIKit

/// Adds an unbound Tuya device to the home over Bluetooth, in three stages the user starts one at a
/// time. The diagnostic log (API names, result codes, byte lengths, flag bits; never a key) can be copied.
struct AddTuyaDeviceView: View {
    @StateObject private var model: AddTuyaDeviceModel
    /// How long "Copied" stays; nil keeps it.
    private let copiedResetSeconds: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    init(model: AddTuyaDeviceModel, copiedResetSeconds: Double?) {
        _model = StateObject(wrappedValue: model)
        self.copiedResetSeconds = copiedResetSeconds
    }

    var body: some View {
        NavigationStack {
            List {
                GlowSection {
                    Text("add.explain")
                    if let name = model.device.localName, !name.isEmpty { Text(name).font(.headline) }
                    if let fc0 = model.current.frameControlByte0Text {
                        Text(verbatim: "fc0 \(fc0), bound bit \(model.releaseRecommended ? "set" : "clear")")
                            .font(.caption.monospaced())
                    }
                }
                GlowSection("add.stages") {
                    stageButton(model.releaseRecommended ? "add.stage.releaseRecommended" : "add.stage.release", .release,
                                enabled: !model.hasRecord)
                    stageButton("add.stage.check", .check, enabled: true)
                    stageButton("add.stage.add", .add, enabled: model.canAdd && !model.hasRecord)
                    stageButton(model.sendIsRetryVerify ? "add.stage.retryVerify" : "add.stage.send", .send,
                                enabled: model.canSend || model.sendIsRetryVerify)
                    if model.isRunning {
                        Button("add.abort", role: .destructive) { model.abort() }
                    }
                    if model.hasRecord && !model.isRunning {
                        Button("add.remove", role: .destructive) { model.removeRecord() }
                    }
                }
                if !model.checkLines.isEmpty {
                    GlowSection("add.check") {
                        Text(model.checkLines.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                if !model.steps.isEmpty {
                    GlowSection("add.steps") {
                        ForEach(model.steps, id: \.step) { row in
                            HStack {
                                Text(row.step.rawValue)
                                Spacer()
                                status(row.status)
                            }
                        }
                    }
                }
                if let notice = model.releaseNotice {
                    GlowSection {
                        switch notice {
                        case .sent: Text("add.release.sent")
                        case .refused: Text("add.release.refused")
                        }
                    }
                }
                if let message = model.message {
                    GlowSection { Text(message).font(.callout.monospaced()).textSelection(.enabled) }
                }
                if model.finished {
                    GlowSection { Label("add.done", systemImage: "checkmark.circle.fill") }
                }
            }
            .glowForm()
            .navigationTitle("add.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("accounts.done") {
                        Task {
                            await model.close()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        UIPasteboard.general.string = model.logText
                        copied = true
                        scheduleCopiedReset()
                    } label: {
                        Label(copied ? "nearby.copied" : "add.copyLog", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.needsCareOnClose)
    }

    private func stageButton(_ title: LocalizedStringKey, _ stage: AddTuyaDeviceModel.Stage, enabled: Bool) -> some View {
        Button(title) { model.start(stage) }
            .disabled(!enabled || model.isRunning)
    }

    @ViewBuilder private func status(_ status: TuyaBLEActivationStatus) -> some View {
        switch status {
        case .started: ProgressView()
        case .done: Image(systemName: "checkmark.circle.fill")
        case .failed(let reason):
            HStack {
                Text(reason).font(.caption).foregroundStyle(Color.glow(.dangerText)).lineLimit(2)
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.glow(.dangerText))
            }
        }
    }

    private func scheduleCopiedReset() {
        guard let seconds = copiedResetSeconds else { return }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            copied = false
        }
    }
}

// Settings › Voice (docs/voice-input.md): the speech models voice input runs
// on this device, each with its size and where it is: Download, its progress
// and Cancel, Delete, or why it failed and Try Again; and which one voice input
// uses. Nothing is downloaded but from here or the mic's first-use alert.

import SwiftUI
import VisorSpeechModels

@MainActor
struct VoiceSettingsSection: View {
    private var models: SpeechModelStore { .shared }
    /// The clean-up pass (WhisperDictationService.cleanupKey): on unless turned off.
    @AppStorage("VisorVoiceCleanup") private var cleanup = true

    var body: some View {
        Section {
            Picker("Model", selection: Binding(get: { models.chosen }, set: { models.chosen = $0 })) {
                ForEach(SpeechModel.offered) { model in
                    Text("\(model.title) (\(Self.megabytes(model)))").tag(model)
                }
            }
            .accessibilityIdentifier("settings-voice-model")
            ForEach(SpeechModel.offered) { model in row(model) }
            Toggle("Clean Up What I Say", isOn: $cleanup)
                .accessibilityIdentifier("settings-voice-cleanup")
        } header: {
            Text("Voice")
        } footer: {
            Text("Voice input runs on this device: what you say never leaves it. Accurate reads code talk best; Fast is quicker on older devices. "
                 + "Clean Up drops fillers and applies your corrections with Apple Intelligence, where this device has it; Original puts back what was heard.")
        }
    }

    @ViewBuilder private func row(_ model: SpeechModel) -> some View {
        switch models.state(of: model) {
        case .absent:
            LabeledContent(model.title) {
                Button("Download (\(Self.megabytes(model)))") { models.download(model) }
                    .accessibilityIdentifier("settings-voice-download-\(model.id)")
            }
        case .downloading(let fraction):
            VStack(alignment: .leading) {
                LabeledContent(model.title) {
                    Button("Cancel") { models.cancel(model) }
                }
                ProgressView(value: fraction)
            }
        case .ready:
            LabeledContent(model.title) {
                Button("Delete", role: .destructive) { models.delete(model) }
                    .accessibilityIdentifier("settings-voice-delete-\(model.id)")
            }
        case .failed(let why):
            VStack(alignment: .leading) {
                LabeledContent(model.title) {
                    Button("Try Again") { models.download(model) }
                }
                Text(why).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    static func megabytes(_ model: SpeechModel) -> String { "\(model.size / 1_000_000) MB" }
}

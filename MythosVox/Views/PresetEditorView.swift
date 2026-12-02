import AVFoundation
import SwiftUI

struct PresetEditorView: View {
    @ObservedObject var store: PresetStore
    let onChange: (VoicePreset) -> Void

    private let voices = AVSpeechSynthesisVoice.speechVoices()

    var body: some View {
        Section("Voice effect") {
            TextField("Preset name", text: nameBinding)

            effectSlider(
                title: "Pitch",
                value: pitchBinding,
                range: -1_200...1_200,
                step: 10,
                formattedValue: "\(Int(store.selectedPreset.pitchCents)) cents"
            )

            effectSlider(
                title: "Distortion",
                value: distortionBinding,
                range: 0...100,
                step: 1,
                formattedValue: "\(Int(store.selectedPreset.distortionMix))%"
            )

            effectSlider(
                title: "Reverb",
                value: reverbBinding,
                range: 0...100,
                step: 1,
                formattedValue: "\(Int(store.selectedPreset.reverbMix))%"
            )
        }

        Section("Speech voice") {
            Picker("Voice", selection: voiceBinding) {
                Text("System Default").tag("")
                ForEach(voices, id: \.identifier) { voice in
                    Text("\(voice.name) (\(voice.language))")
                        .tag(voice.identifier)
                }
            }

            effectSlider(
                title: "Rate",
                value: rateBinding,
                range: AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate,
                step: 0.01,
                formattedValue: String(format: "%.2f", store.selectedPreset.ttsRate)
            )
        }
    }

    private var nameBinding: Binding<String> {
        Binding(
            get: { store.selectedPreset.name },
            set: { newName in
                updatePreset { $0.name = newName }
            }
        )
    }

    private var pitchBinding: Binding<Float> {
        Binding(
            get: { store.selectedPreset.pitchCents },
            set: { newValue in
                updatePreset { $0.pitchCents = newValue }
            }
        )
    }

    private var distortionBinding: Binding<Float> {
        Binding(
            get: { store.selectedPreset.distortionMix },
            set: { newValue in
                updatePreset { $0.distortionMix = newValue }
            }
        )
    }

    private var reverbBinding: Binding<Float> {
        Binding(
            get: { store.selectedPreset.reverbMix },
            set: { newValue in
                updatePreset { $0.reverbMix = newValue }
            }
        )
    }

    private var voiceBinding: Binding<String> {
        Binding(
            get: { store.selectedPreset.ttsVoice ?? "" },
            set: { identifier in
                updatePreset { preset in
                    preset.ttsVoice = identifier.isEmpty ? nil : identifier
                    if let voice = voices.first(where: { $0.identifier == identifier }) {
                        preset.ttsLanguage = voice.language
                    }
                }
            }
        )
    }

    private var rateBinding: Binding<Float> {
        Binding(
            get: { store.selectedPreset.ttsRate },
            set: { newValue in
                updatePreset { $0.ttsRate = newValue }
            }
        )
    }

    private func updatePreset(_ transform: (inout VoicePreset) -> Void) {
        store.updateSelected(transform)
        onChange(store.selectedPreset)
    }

    private func effectSlider(
        title: String,
        value: Binding<Float>,
        range: ClosedRange<Float>,
        step: Float,
        formattedValue: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(formattedValue)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
        .accessibilityElement(children: .combine)
    }
}

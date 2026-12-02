import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var presetStore = PresetStore()
    @StateObject private var audio = AudioEngineController()

    @State private var lineText = "Beyond the old gate, the forest remembers."
    @State private var isImportingAmbiance = false
    @State private var presentedError: PresentedError?

    var body: some View {
        NavigationSplitView {
            presetList
                .navigationTitle("Presets")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button(action: presetStore.addPreset) {
                            Label("New preset", systemImage: "plus")
                        }
                        Menu {
                            Button("Duplicate", action: presetStore.duplicateSelected)
                            Button(
                                "Delete",
                                role: .destructive,
                                action: presetStore.deleteSelected
                            )
                            .disabled(presetStore.presets.count == 1)
                        } label: {
                            Label("Preset actions", systemImage: "ellipsis.circle")
                        }
                    }
                }
        } detail: {
            Form {
                audioSection
                PresetEditorView(store: presetStore, onChange: audio.apply)
                volumesSection
                linesSection
                ambianceSection
            }
            .formStyle(.grouped)
            .navigationTitle(presetStore.selectedPreset.name)
            .frame(minWidth: 420, minHeight: 560)
        }
        .onAppear {
            audio.apply(presetStore.selectedPreset)
        }
        .onChange(of: presetStore.selectedPresetID) {
            audio.apply(presetStore.selectedPreset)
        }
        .onChange(of: presetStore.errorMessage) {
            if let message = presetStore.errorMessage {
                presentedError = PresentedError(title: "Unable to update library", message: message)
                presetStore.errorMessage = nil
            }
        }
        .fileImporter(
            isPresented: $isImportingAmbiance,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false,
            onCompletion: handleAmbianceImport
        )
        .alert(item: $presentedError) { error in
            Alert(
                title: Text(error.title),
                message: Text(error.message),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    private var presetList: some View {
        List(presetStore.presets) { preset in
            Button {
                presetStore.selectedPresetID = preset.id
            } label: {
                HStack {
                    Text(preset.name)
                    Spacer()
                    if preset.id == presetStore.selectedPresetID {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var audioSection: some View {
        Section("Audio engine") {
            HStack {
                Label(audio.state.label, systemImage: stateSymbol)
                    .foregroundStyle(stateColor)
                Spacer()
                if audio.state == .running {
                    Button("Stop", role: .destructive, action: audio.stop)
                } else {
                    Button("Start") {
                        Task {
                            await audio.start()
                        }
                    }
                    .disabled(audio.state == .starting)
                }
            }

            Label(
                "Synthesized lines run through the selected voice effects. Dictation input comes later.",
                systemImage: "waveform.path.ecg"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private var volumesSection: some View {
        Section("Volumes") {
            volumeSlider(
                title: "Voice",
                systemImage: "waveform",
                value: $audio.voiceVolume
            )
            volumeSlider(
                title: "Speech",
                systemImage: "text.bubble",
                value: $audio.speechVolume
            )
            volumeSlider(
                title: "Ambiance",
                systemImage: "leaf",
                value: $audio.ambianceVolume
            )
            volumeSlider(
                title: "Master",
                systemImage: "speaker.wave.3",
                value: $audio.masterVolume
            )
        }
    }

    private var linesSection: some View {
        Section("Lines") {
            TextEditor(text: $lineText)
                .frame(minHeight: 88)

            HStack {
                Button {
                    speakAndSaveLine()
                } label: {
                    Label("Speak & Save", systemImage: "play.fill")
                }
                .disabled(lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Stop", action: audio.stopSpeaking)
            }

            if !presetStore.recentLines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    ForEach(presetStore.recentLines) { line in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.text)
                                    .lineLimit(2)
                                Text(presetStore.preset(for: line.presetID).name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                respeak(line)
                            } label: {
                                Label("Speak again", systemImage: "arrow.clockwise")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
            }
        }
    }

    private var ambianceSection: some View {
        Section("Looping ambiance") {
            if let ambianceName = audio.ambianceName {
                HStack {
                    Label(ambianceName, systemImage: "music.note")
                    Spacer()
                    Button("Remove", role: .destructive, action: audio.removeAmbiance)
                }
            } else {
                Text("No audio imported")
                    .foregroundStyle(.secondary)
            }

            Button {
                isImportingAmbiance = true
            } label: {
                Label("Import audio…", systemImage: "square.and.arrow.down")
            }
        }
    }

    private func volumeSlider(
        title: String,
        systemImage: String,
        value: Binding<Float>
    ) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
                .frame(width: 110, alignment: .leading)
            Slider(value: value, in: 0...1)
            Text("\(Int(value.wrappedValue * 100))%")
                .frame(width: 46, alignment: .trailing)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var stateSymbol: String {
        switch audio.state {
        case .stopped:
            "stop.circle"
        case .starting:
            "ellipsis.circle"
        case .running:
            "waveform.circle.fill"
        case .failed:
            "exclamationmark.triangle"
        }
    }

    private var stateColor: Color {
        switch audio.state {
        case .running:
            .green
        case .failed:
            .red
        default:
            .secondary
        }
    }

    private func handleAmbianceImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else {
                return
            }
            try audio.importAmbiance(from: url)
        } catch {
            presentedError = PresentedError(
                title: "Unable to import ambiance",
                message: error.localizedDescription
            )
        }
    }

    private func speakAndSaveLine() {
        let text = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = presetStore.selectedPreset

        Task {
            do {
                try await audio.speak(text, preset: preset)
                try presetStore.saveSpokenLine(text: text, preset: preset)
            } catch {
                presentedError = PresentedError(
                    title: "Unable to speak line",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func respeak(_ line: SpokenLine) {
        let preset = presetStore.preset(for: line.presetID)

        Task {
            do {
                presetStore.selectedPresetID = preset.id
                audio.apply(preset)
                try await audio.speak(line.text, preset: preset)
                try presetStore.markLineSpoken(line)
            } catch {
                presentedError = PresentedError(
                    title: "Unable to speak line",
                    message: error.localizedDescription
                )
            }
        }
    }
}

private struct PresentedError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

#Preview {
    ContentView()
}

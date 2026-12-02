import Combine
import Foundation

@MainActor
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [VoicePreset]
    @Published private(set) var recentLines: [SpokenLine]
    @Published var errorMessage: String?
    @Published var selectedPresetID: VoicePreset.ID {
        didSet {
            do {
                try repository.saveSelectedPresetID(selectedPresetID)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private let repository: MythosVoxRepository

    init(repository: MythosVoxRepository = MythosVoxRepository()) {
        self.repository = repository

        do {
            let snapshot = try repository.loadPresetSnapshot()
            presets = snapshot.presets
            selectedPresetID = snapshot.selectedPresetID
            recentLines = try repository.recentLines()
        } catch {
            presets = VoicePreset.defaults
            selectedPresetID = VoicePreset.defaults[0].id
            recentLines = []
            errorMessage = error.localizedDescription
        }
    }

    var selectedPreset: VoicePreset {
        presets.first { $0.id == selectedPresetID } ?? presets[0]
    }

    func preset(for id: UUID) -> VoicePreset {
        presets.first { $0.id == id } ?? selectedPreset
    }

    func updateSelected(_ transform: (inout VoicePreset) -> Void) {
        guard let index = presets.firstIndex(where: { $0.id == selectedPresetID }) else {
            return
        }

        transform(&presets[index])
        do {
            try repository.upsertPreset(presets[index])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addPreset() {
        let preset = VoicePreset(
            name: "New Preset",
            pitchCents: selectedPreset.pitchCents,
            distortionMix: selectedPreset.distortionMix,
            reverbMix: selectedPreset.reverbMix,
            ttsVoice: selectedPreset.ttsVoice,
            ttsRate: selectedPreset.ttsRate,
            ttsLanguage: selectedPreset.ttsLanguage
        )
        do {
            try repository.appendPreset(preset)
            presets.append(preset)
            selectedPresetID = preset.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func duplicateSelected() {
        let sourcePreset = selectedPreset
        let copy = VoicePreset(
            name: "\(sourcePreset.name) Copy",
            pitchCents: sourcePreset.pitchCents,
            distortionMix: sourcePreset.distortionMix,
            reverbMix: sourcePreset.reverbMix,
            ttsVoice: sourcePreset.ttsVoice,
            ttsRate: sourcePreset.ttsRate,
            ttsLanguage: sourcePreset.ttsLanguage
        )
        do {
            try repository.appendPreset(copy)
            presets.append(copy)
            selectedPresetID = copy.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSelected() {
        guard presets.count > 1,
              let index = presets.firstIndex(where: { $0.id == selectedPresetID })
        else {
            return
        }

        do {
            try repository.deletePreset(id: selectedPresetID)
            presets.remove(at: index)
            selectedPresetID = presets[min(index, presets.count - 1)].id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveSpokenLine(text: String, preset: VoicePreset) throws {
        let line = try repository.saveSpokenLine(
            text: text,
            presetID: preset.id,
            language: preset.ttsLanguage
        )
        recentLines.insert(line, at: 0)
        recentLines = Array(recentLines.prefix(8))
    }

    func markLineSpoken(_ line: SpokenLine) throws {
        if let updatedLine = try repository.markLineSpoken(id: line.id),
           let index = recentLines.firstIndex(where: { $0.id == line.id }) {
            recentLines[index] = updatedLine
            recentLines.sort {
                ($0.lastSpokenAt ?? $0.createdAt) > ($1.lastSpokenAt ?? $1.createdAt)
            }
        }
    }
}

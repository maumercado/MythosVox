# MythosVox

MythosVox is a native SwiftUI app for turning dictated character lines into
processed speech over optional ambiance. This slice prepares the speak side of
the decided dictate → transcribe → synthesize pipeline. The dictation input
itself comes later from echo-core.

Live mic monitoring has been removed. The microphone is no longer connected
directly into the effects graph.

## Current Capabilities

- Type a line, synthesize it with `AVSpeechSynthesizer`, route its PCM buffers
  through the selected voice effects, and save it as a recent line.
- Re-speak recent lines with their saved preset.
- Pitch adjustment in cents (`-1200...1200`), distortion wet/dry mix, and
  reverb wet/dry mix.
- Per-preset TTS voice, speech rate, and language.
- Editable, duplicable, and deletable voice presets.
- GRDB-backed SQLite persistence in
  `Application Support/MythosVox/MythosVox.sqlite`.
- One-time import of existing UserDefaults presets and selected preset.
- User-selected audio imported into the sandbox and looped as ambiance.
- Independent voice, speech, ambiance, and master volume controls.
- One adaptive SwiftUI interface for native macOS and iPadOS.

Voice cloning, generated ambiance, dictation capture, transcription, recording,
and export are intentionally outside this slice.

## Requirements

- Xcode 27 or newer.
- macOS 27 or newer.
- iPadOS 27 or newer.

The target builds in Swift 6 language mode. The only third-party dependency is
[GRDB.swift](https://github.com/groue/GRDB.swift), pinned by Swift Package
Manager with an up-to-next-major requirement from `7.12.1`.

## Run

1. Open `MythosVox.xcodeproj`.
2. Select the shared `MythosVox` scheme.
3. Select a Mac, iPad simulator, or physical iPad.
4. Configure your Apple development team when deploying to a physical device.
5. Run, choose or edit a preset, type a line, and use **Speak & Save**.

Command-line checks:

```sh
xcodebuild test \
  -project MythosVox.xcodeproj \
  -scheme MythosVox \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/dd-mv-speak \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project MythosVox.xcodeproj \
  -scheme MythosVox \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/dd-mv-speak-ios \
  CODE_SIGNING_ALLOWED=NO
```

## Architecture

```text
MythosVox/
├── App/
│   └── MythosVoxApp.swift          App and scene entry point
├── Audio/
│   └── AudioEngineController.swift Audio graph, TTS buffer scheduling, ambiance
├── Models/
│   └── VoicePreset.swift           Preset domain model and seed presets
├── Services/
│   ├── Persistence.swift           GRDB repository, migrations, legacy import
│   └── PresetStore.swift           SwiftUI-facing preset and line state
├── Views/
│   ├── ContentView.swift           Workspace and line actions
│   └── PresetEditorView.swift      Effects and TTS preset editing
├── MythosVox.entitlements          macOS sandbox/audio/file entitlements
└── PrivacyInfo.xcprivacy           Required-reason API declaration
```

`ContentView` owns `PresetStore` and `AudioEngineController`. Views send user
intent to those objects; they do not manipulate audio nodes or write SQLite
directly. `PresetStore` remains the source of truth for visible presets,
selection, and recent lines while `MythosVoxRepository` owns database reads,
writes, migrations, and legacy import.

## Audio Topology

```text
AVSpeechSynthesizer.write buffers
      │
      ▼
Speech AVAudioPlayerNode      speech volume
      │
      ▼
AVAudioUnitTimePitch          pitch in cents
      │
      ▼
AVAudioUnitDistortion         wet/dry mix from selected preset
      │
      ▼
AVAudioUnitReverb             wet/dry mix from selected preset
      │
      ▼
Voice mixer ─────────────────┐
                             ├──► Main mixer ──► System output
Ambiance player              │        ▲
      │                      │        │
      ▼                      │    master volume
Ambiance mixer ──────────────┘
```

The engine starts on demand before speaking or ambiance playback. TTS buffers
are converted to the graph input format when needed before being scheduled on
the speech player. The app uses the macOS 27/iOS 27 throwing AVFAudio APIs:
`connectNode(_:to:format:)` and `playAudio()`.

## Persistence

The database lives at:

```text
Application Support/MythosVox/MythosVox.sqlite
```

Migration `v1_voice_library` creates:

- `presets(id TEXT PK, name, pitch_cents, distortion_mix, reverb_mix, tts_voice, tts_rate, tts_language, sort_order)`
- `lines(id TEXT PK, text, transcript_raw, preset_id FK, language, created_at, last_spoken_at)`
- `scripts(id, name, created_at)`
- `script_lines(script_id, line_id, position)`
- `app_state(key, value)` for the selected preset

On first launch with an empty database, the repository imports legacy
`UserDefaults` presets and selection. Decode failures throw before SQLite is
changed, and the legacy defaults are left untouched. If no legacy presets
exist, stable seed presets are inserted.

## Platform Behavior

- iPadOS configures `AVAudioSession` as `.playback` and mixes with other audio.
- macOS uses the system audio route for playback.
- The generated Info.plist keeps a microphone usage string for the later
  dictation input.
- macOS keeps App Sandbox, microphone input, and read-only user-selected file
  access entitlements for the planned dictate step and ambiance import.
- The privacy manifest still declares UserDefaults access because legacy preset
  import reads the app's existing defaults.

## Constraints

- No live mic monitoring.
- No dictation capture or transcription yet.
- No voice cloning, model inference, cloud audio upload, accounts, or backend.
- No generated ambiance.
- No recording or export.
- No audio-session interruption or route-change recovery yet.
- No restoration of imported ambiance metadata after relaunch.
- No automated AVFoundation integration tests; audio behavior still needs
  manual device/simulator verification.

## Next Steps

1. Wire push-to-talk dictation through echo-core and Parakeet.
2. Feed transcribed text into the existing line flow as `transcript_raw` plus
   editable `text`.
3. Persist and restore imported ambiance metadata.
4. Add audio interruption and route-change handling.
5. Add script UI on top of the existing `scripts` and `script_lines` tables.

import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioEngineController: ObservableObject {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)

        var label: String {
            switch self {
            case .stopped:
                "Stopped"
            case .starting:
                "Starting…"
            case .running:
                "Ready"
            case .failed(let message):
                message
            }
        }
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var ambianceName: String?
    @Published var voiceVolume: Float = 0.85 {
        didSet { voiceMixer.outputVolume = voiceVolume }
    }
    @Published var speechVolume: Float = 0.8
    @Published var ambianceVolume: Float = 0.45 {
        didSet { ambianceMixer.outputVolume = ambianceVolume }
    }
    @Published var masterVolume: Float = 0.9 {
        didSet { engine.mainMixerNode.outputVolume = masterVolume }
    }

    private let engine = AVAudioEngine()
    private let pitchEffect = AVAudioUnitTimePitch()
    private let distortionEffect = AVAudioUnitDistortion()
    private let reverbEffect = AVAudioUnitReverb()
    private let speechPlayer = AVAudioPlayerNode()
    private let voiceMixer = AVAudioMixerNode()
    private let ambiancePlayer = AVAudioPlayerNode()
    private let ambianceMixer = AVAudioMixerNode()
    private let speechSynthesizer = AVSpeechSynthesizer()

    private var ambianceFile: AVAudioFile?
    private var isGraphConfigured = false
    private var speechFormat: AVAudioFormat?
    private var speechGeneration = 0
    private var shouldLoopAmbiance = false
    private var ambianceLoopGeneration = 0

    init() {
        engine.attach(speechPlayer)
        engine.attach(pitchEffect)
        engine.attach(distortionEffect)
        engine.attach(reverbEffect)
        engine.attach(voiceMixer)
        engine.attach(ambiancePlayer)
        engine.attach(ambianceMixer)

        distortionEffect.loadFactoryPreset(.speechRadioTower)
        reverbEffect.loadFactoryPreset(.mediumHall)
        voiceMixer.outputVolume = voiceVolume
        ambianceMixer.outputVolume = ambianceVolume
        engine.mainMixerNode.outputVolume = masterVolume
    }

    func apply(_ preset: VoicePreset) {
        pitchEffect.pitch = preset.pitchCents
        distortionEffect.wetDryMix = preset.distortionMix
        reverbEffect.wetDryMix = preset.reverbMix
    }

    func start() async {
        guard state != .running, state != .starting else {
            return
        }

        state = .starting
        do {
            try configureAudioSession()
            try configureGraphIfNeeded()
            engine.prepare()
            try engine.start()
            state = .running
            startAmbianceLoopIfAvailable()
        } catch {
            engine.stop()
            deactivateAudioSession()
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        shouldLoopAmbiance = false
        ambianceLoopGeneration += 1
        speechGeneration += 1
        speechSynthesizer.stopSpeaking(at: .immediate)
        speechPlayer.stop()
        ambiancePlayer.stop()
        engine.stop()
        deactivateAudioSession()
        state = .stopped
    }

    func speak(_ text: String, preset: VoicePreset) async throws {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return
        }

        try await startIfNeeded()
        apply(preset)

        speechGeneration += 1
        let generation = speechGeneration
        speechSynthesizer.stopSpeaking(at: .immediate)
        speechPlayer.stop()
        try speechPlayer.playAudio()

        let utterance = AVSpeechUtterance(string: trimmedText)
        utterance.volume = 1
        utterance.rate = preset.ttsRate
        utterance.voice = preset.ttsVoice
            .flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice(language: preset.ttsLanguage)
        speechSynthesizer.write(utterance) { [weak self] buffer in
            Task { @MainActor [weak self] in
                self?.scheduleSpeechBuffer(buffer, generation: generation)
            }
        }
    }

    func stopSpeaking() {
        speechGeneration += 1
        speechSynthesizer.stopSpeaking(at: .immediate)
        speechPlayer.stop()
    }

    func importAmbiance(from sourceURL: URL) throws {
        let hasSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let destinationURL = try persistentAmbianceURL(for: sourceURL)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destinationURL)

        shouldLoopAmbiance = false
        ambianceLoopGeneration += 1
        ambiancePlayer.stop()
        ambianceFile = try AVAudioFile(forReading: destinationURL)
        ambianceName = sourceURL.deletingPathExtension().lastPathComponent
        startAmbianceLoopIfAvailable()
    }

    func removeAmbiance() {
        shouldLoopAmbiance = false
        ambianceLoopGeneration += 1
        ambiancePlayer.stop()
        ambianceFile = nil
        ambianceName = nil
    }

    private func configureGraphIfNeeded() throws {
        guard !isGraphConfigured else {
            return
        }

        let outputFormat = engine.outputNode.inputFormat(forBus: 0)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: outputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioEngineError.invalidSpeechFormat
        }
        speechFormat = format

        try engine.connectNode(speechPlayer, to: pitchEffect, format: format)
        try engine.connectNode(pitchEffect, to: distortionEffect, format: nil)
        try engine.connectNode(distortionEffect, to: reverbEffect, format: nil)
        try engine.connectNode(reverbEffect, to: voiceMixer, format: nil)
        try engine.connectNode(voiceMixer, to: engine.mainMixerNode, format: nil)

        try engine.connectNode(ambiancePlayer, to: ambianceMixer, format: nil)
        try engine.connectNode(ambianceMixer, to: engine.mainMixerNode, format: nil)
        isGraphConfigured = true
    }

    private func startIfNeeded() async throws {
        guard state != .running else {
            return
        }
        await start()
        if case .failed(let message) = state {
            throw AudioEngineError.engineStartFailed(message)
        }
    }

    private func scheduleSpeechBuffer(_ buffer: AVAudioBuffer, generation: Int) {
        guard generation == speechGeneration,
              let sourceBuffer = buffer as? AVAudioPCMBuffer,
              sourceBuffer.frameLength > 0,
              let outputBuffer = convertSpeechBufferIfNeeded(sourceBuffer)
        else {
            return
        }

        outputBuffer.frameLength = min(outputBuffer.frameLength, outputBuffer.frameCapacity)
        speechPlayer.volume = speechVolume
        speechPlayer.scheduleBuffer(outputBuffer, at: nil)
    }

    private func convertSpeechBufferIfNeeded(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let speechFormat else {
            return nil
        }

        guard !buffer.format.isCompatible(with: speechFormat) else {
            return buffer
        }

        guard let converter = AVAudioConverter(from: buffer.format, to: speechFormat) else {
            state = .failed("Unable to convert synthesized speech format")
            return nil
        }

        let ratio = speechFormat.sampleRate / buffer.format.sampleRate
        let frameCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let convertedBuffer = AVAudioPCMBuffer(
            pcmFormat: speechFormat,
            frameCapacity: frameCapacity
        ) else {
            state = .failed("Unable to allocate synthesized speech buffer")
            return nil
        }

        var didProvideInput = false
        var conversionError: NSError?
        converter.convert(to: convertedBuffer, error: &conversionError) { _, status in
            if didProvideInput {
                status.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            status.pointee = .haveData
            return buffer
        }

        if let conversionError {
            state = .failed(conversionError.localizedDescription)
            return nil
        }
        return convertedBuffer
    }

    private func startAmbianceLoopIfAvailable() {
        guard state == .running, let ambianceFile else {
            return
        }

        shouldLoopAmbiance = true
        ambianceLoopGeneration += 1
        let generation = ambianceLoopGeneration
        // Queue one repeat ahead so main-actor callback latency cannot create
        // an audible gap between loops.
        scheduleAmbianceLoop(ambianceFile, generation: generation)
        scheduleAmbianceLoop(ambianceFile, generation: generation)
        if !ambiancePlayer.isPlaying {
            do {
                try ambiancePlayer.playAudio()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private func scheduleAmbianceLoop(_ file: AVAudioFile, generation: Int) {
        ambiancePlayer.scheduleFile(
            file,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.shouldLoopAmbiance,
                      generation == self.ambianceLoopGeneration,
                      let ambianceFile = self.ambianceFile
                else {
                    return
                }
                self.scheduleAmbianceLoop(
                    ambianceFile,
                    generation: generation
                )
            }
        }
    }

    private func persistentAmbianceURL(for sourceURL: URL) throws -> URL {
        let fileManager = FileManager.default
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let appDirectory = applicationSupport.appendingPathComponent(
            "MythosVox",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: appDirectory,
            withIntermediateDirectories: true
        )
        return appDirectory
            .appendingPathComponent("ambiance")
            .appendingPathExtension(sourceURL.pathExtension)
    }

    private func configureAudioSession() throws {
#if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playback,
            mode: .default,
            options: [.mixWithOthers]
        )
        try session.setActive(true)
#endif
    }

    private func deactivateAudioSession() {
#if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
#endif
    }
}

private enum AudioEngineError: LocalizedError {
    case engineStartFailed(String)
    case invalidSpeechFormat

    var errorDescription: String? {
        switch self {
        case .engineStartFailed(let message):
            message
        case .invalidSpeechFormat:
            "Unable to configure synthesized speech format"
        }
    }
}

private extension AVAudioFormat {
    func isCompatible(with other: AVAudioFormat) -> Bool {
        commonFormat == other.commonFormat
            && sampleRate == other.sampleRate
            && channelCount == other.channelCount
            && isInterleaved == other.isInterleaved
    }
}

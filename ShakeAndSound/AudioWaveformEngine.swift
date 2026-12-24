import Foundation
import AVFoundation
import Speech
import Combine

nonisolated public struct AcousticVoiceFeatures: Sendable {
    public let level: Float
    public let bands: [Float]
    public let pitchHz: Float
    public let spectralCentroid: Float
    public let isVoiceActive: Bool
}

/// Takes the buffers of the microphone tap on the audio thread and hands them on.
///
/// The tap runs outside the main actor, so everything it touches lives here: the current
/// recognition request behind a lock, and the analysis on a serial queue of its own.
nonisolated final class AudioTapPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var isClosed = false

    private let analysisQueue = DispatchQueue(label: "ShakeAndSound.audio-analysis", qos: .userInitiated)
    private let soundAnalysis: SoundAnalysisSession?
    private let sampleRate: Double
    private let onFeatures: @Sendable (AcousticVoiceFeatures) -> Void

    init(
        sampleRate: Double,
        request: SFSpeechAudioBufferRecognitionRequest?,
        soundAnalysis: SoundAnalysisSession?,
        onFeatures: @escaping @Sendable (AcousticVoiceFeatures) -> Void
    ) {
        self.sampleRate = sampleRate
        self.request = request
        self.soundAnalysis = soundAnalysis
        self.onFeatures = onFeatures
    }

    func setRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock { request = newRequest }
    }

    func close() {
        lock.withLock {
            isClosed = true
            request = nil
        }
    }

    /// Built here and not in the main-actor class: a closure written there would be isolated to the
    /// main actor and stop the app as soon as the audio thread calls it.
    func makeTapBlock() -> AVAudioNodeTapBlock {
        { [self] buffer, _ in receive(buffer) }
    }

    private func receive(_ buffer: AVAudioPCMBuffer) {
        let isOpen = lock.withLock {
            // Appended under the lock, so that nothing is appended after `endAudio`.
            request?.append(buffer)
            return !isClosed
        }
        guard isOpen else { return }

        // The engine delivers a new buffer each time and no longer writes to this one.
        nonisolated(unsafe) let buffer = buffer
        analysisQueue.async { [self] in
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            onFeatures(AudioWaveformEngine.analyzeSamples(samples, sampleRate: sampleRate))
            soundAnalysis?.analyze(buffer)
        }
    }
}

/// Captures microphone input and publishes its level, spectrum and pitch.
@MainActor
public final class AudioWaveformEngine: ObservableObject {
    public static let shared = AudioWaveformEngine()

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var audioLevel: Float = 0.0          // 0 ... 1, smoothed
    @Published public private(set) var rawLevel: Float = 0.0            // 0 ... 1, of the last buffer
    @Published public private(set) var frequencyBands: [Float] = AudioWaveformEngine.idleBands
    @Published public private(set) var currentPitchHz: Float = 0.0
    @Published public private(set) var isVoiceActive: Bool = false
    @Published public private(set) var recordingDuration: TimeInterval = 0.0

    public var onAcousticFeatures: ((AcousticVoiceFeatures) -> Void)?
    /// Called when the input device disappeared and recording could not go on.
    public var onInterrupted: ((String) -> Void)?

    private var audioEngine: AVAudioEngine?
    private var pipeline: AudioTapPipeline?
    private var configurationObserver: NSObjectProtocol?
    private var restartPolicy = RestartPolicy(limit: 5, interval: 10.0)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var timer: Timer?
    private var startTime: Date?

    private static let idleBands = [Float](repeating: 0.05, count: SpectrumAnalyzer.bandCount)
    private let smoothingFactor: Float = 0.35

    public init() {}

    // MARK: - Start / Stop
    public func start() throws {
        guard !isRunning else { return }
        restartPolicy.reset()
        try startEngine()

        isRunning = true
        let start = Date()
        startTime = start
        recordingDuration = 0
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordingDuration = Date().timeIntervalSince(start)
            }
        }
    }

    public func stop() {
        stopEngine()
        timer?.invalidate()
        timer = nil
        startTime = nil
        AudioClassifierService.shared.reset()

        isRunning = false
        audioLevel = 0.0
        rawLevel = 0.0
        currentPitchHz = 0.0
        isVoiceActive = false
        frequencyBands = Self.idleBands
    }

    /// Directs the microphone buffers to a recognition request, also while recording.
    func setRecognitionRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        request = newRequest
        pipeline?.setRequest(newRequest)
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "AudioWaveformEngine", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "사용할 수 있는 마이크가 없습니다."
            ])
        }

        let pipeline = AudioTapPipeline(
            sampleRate: format.sampleRate,
            request: request,
            soundAnalysis: AudioClassifierService.shared.makeSession(format: format),
            onFeatures: { [weak self] features in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    self.updateLevels(features: features)
                    self.onAcousticFeatures?(features)
                }
            }
        )

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: pipeline.makeTapBlock())
        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            pipeline.close()
            throw error
        }

        self.audioEngine = engine
        self.pipeline = pipeline
        // The engine stops by itself when the input device or its format changes.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleConfigurationChange() }
        }
    }

    private func stopEngine() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        pipeline?.close()
        pipeline = nil
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
    }

    private func handleConfigurationChange() {
        guard isRunning, audioEngine?.isRunning == false else { return }
        stopEngine()
        do {
            guard restartPolicy.shouldRestart(at: ProcessInfo.processInfo.systemUptime) else {
                throw NSError(domain: "AudioWaveformEngine", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "마이크 설정이 계속 바뀝니다."
                ])
            }
            try startEngine()
        } catch {
            stop()
            onInterrupted?("마이크 입력이 끊겨 녹음을 멈췄습니다: \(error.localizedDescription)")
        }
    }

    private func updateLevels(features: AcousticVoiceFeatures) {
        rawLevel = features.level
        audioLevel = audioLevel * (1.0 - smoothingFactor) + features.level * smoothingFactor

        if features.pitchHz > 60.0 {
            currentPitchHz = currentPitchHz == 0.0 ? features.pitchHz : (currentPitchHz * 0.7 + features.pitchHz * 0.3)
        } else if !features.isVoiceActive {
            currentPitchHz = 0.0
        }
        isVoiceActive = features.isVoiceActive
        frequencyBands = zip(frequencyBands, features.bands).map { $0 * 0.4 + $1 * 0.6 }
    }

    public nonisolated static func analyzeSamples(
        _ samples: [Float],
        sampleRate: Double = 48_000.0
    ) -> AcousticVoiceFeatures {
        let analysis = ProceduralAudioSynthesizer.analyzePCM(samples: samples, sampleRate: sampleRate)
        return AcousticVoiceFeatures(
            level: analysis.normalizedLevel,
            bands: analysis.frequencyBands,
            pitchHz: analysis.fundamentalPitchHz,
            spectralCentroid: analysis.spectralCentroid,
            isVoiceActive: analysis.isVoiceActive
        )
    }
}

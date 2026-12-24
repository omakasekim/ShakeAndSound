import Foundation
import SoundAnalysis
import AVFoundation
import Combine

nonisolated public struct SoundEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp = Date()
    public let label: String
    public let confidence: Double
}

/// Receives classification results on the analysis queue.
nonisolated private final class SoundAnalysisObserver: NSObject, SNResultsObserving, @unchecked Sendable {
    private let onClassification: @Sendable (String, Double) -> Void
    private let onFailure: @Sendable (String) -> Void

    init(
        onClassification: @escaping @Sendable (String, Double) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.onClassification = onClassification
        self.onFailure = onFailure
        super.init()
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let top = (result as? SNClassificationResult)?.classifications.first else { return }
        onClassification(top.identifier, Double(top.confidence))
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        onFailure(error.localizedDescription)
    }
}

/// One sound analysis of one recording. Everything here runs on the serial analysis queue of
/// `AudioTapPipeline`, never on the main thread.
nonisolated final class SoundAnalysisSession {
    private let analyzer: SNAudioStreamAnalyzer
    private let observer: SoundAnalysisObserver
    private var framePosition: AVAudioFramePosition = 0

    fileprivate init(format: AVAudioFormat, observer: SoundAnalysisObserver) throws {
        self.analyzer = SNAudioStreamAnalyzer(format: format)
        self.observer = observer
        try analyzer.add(SNClassifySoundRequest(classifierIdentifier: .version1), withObserver: observer)
    }

    func analyze(_ buffer: AVAudioPCMBuffer) {
        analyzer.analyze(buffer, atAudioFramePosition: framePosition)
        framePosition += AVAudioFramePosition(buffer.frameLength)
    }
}

/// Names the sounds that Apple's sound classifier hears and points out coughs, typing and similar
/// noises. It only reports them. The classifier looks at windows of three seconds, so a noise is
/// known too late to be cut out without also cutting out speech.
@MainActor
public final class AudioClassifierService: ObservableObject {
    public static let shared = AudioClassifierService()

    @Published public private(set) var currentSoundLabel: String = "대기"
    @Published public private(set) var isNoiseDetected: Bool = false
    @Published public private(set) var noiseEvents: [SoundEvent] = []
    @Published public private(set) var errorMessage: String? = nil
    /// Takes effect with the next recording.
    @Published public var isDetectionEnabled: Bool = true

    private let minimumConfidence = 0.5
    private var noiseResetTask: Task<Void, Never>?
    private var sessionNumber = 0

    /// Identifiers of the `.version1` classifier that count as noise, with their display names.
    private static let noiseNames: [String: String] = [
        "cough": "기침",
        "sneeze": "재채기",
        "gasp": "헐떡임",
        "sigh": "한숨",
        "snoring": "코골이",
        "laughter": "웃음",
        "applause": "박수갈채",
        "clapping": "손뼉",
        "cheering": "환호",
        "typing": "타자",
        "typing_computer_keyboard": "키보드",
        "click": "딸깍 소리"
    ]

    public init() {}

    /// Creates the analysis for a new recording, or nil if detection is off or unavailable.
    func makeSession(format: AVAudioFormat) -> SoundAnalysisSession? {
        reset()
        guard isDetectionEnabled else { return nil }

        let number = sessionNumber
        let observer = SoundAnalysisObserver(
            onClassification: { [weak self] identifier, confidence in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionNumber == number else { return }
                    self.handle(identifier: identifier, confidence: confidence)
                }
            },
            onFailure: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionNumber == number else { return }
                    self.errorMessage = "소리 분류가 중단되었습니다: \(message)"
                }
            }
        )
        do {
            return try SoundAnalysisSession(format: format, observer: observer)
        } catch {
            errorMessage = "소리 분류를 시작할 수 없습니다: \(error.localizedDescription)"
            return nil
        }
    }

    public func reset() {
        sessionNumber += 1
        noiseResetTask?.cancel()
        noiseResetTask = nil
        currentSoundLabel = "대기"
        isNoiseDetected = false
        errorMessage = nil
    }

    private func handle(identifier: String, confidence: Double) {
        guard confidence >= minimumConfidence else { return }

        if let name = Self.noiseNames[identifier] {
            isNoiseDetected = true
            currentSoundLabel = "\(name) (\(Int(confidence * 100))%)"
            noiseEvents.insert(SoundEvent(label: name, confidence: confidence), at: 0)
            if noiseEvents.count > 20 { noiseEvents.removeLast() }

            // A later noise extends the notice; the timer of the earlier one must not end it.
            noiseResetTask?.cancel()
            noiseResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.isNoiseDetected = false
            }
        } else if !isNoiseDetected {
            currentSoundLabel = identifier == "speech" ? "말소리" : identifier.replacingOccurrences(of: "_", with: " ")
        }
    }
}

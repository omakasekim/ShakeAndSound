import Foundation
import Speech
import NaturalLanguage
import AVFoundation
import Combine

/// The average pitch heard while a speaker was selected. Not a voiceprint: people with a similar
/// pitch cannot be told apart.
nonisolated public struct SpeakerPitchProfile: Sendable, Identifiable {
    public let id: Int // 1, 2, 3
    public var averagePitchHz: Float
    public var sampleCount: Int = 0

    public var pitchDescription: String {
        guard sampleCount > 0 else { return "기준값 \(Int(averagePitchHz)) Hz" }
        let hz = Int(averagePitchHz)
        if averagePitchHz < 140 { return "\(hz) Hz, 낮은 음" }
        if averagePitchHz < 195 { return "\(hz) Hz, 중간 음" }
        return "\(hz) Hz, 높은 음"
    }
}

public enum SupportedLocale: String, CaseIterable, Identifiable {
    case korean = "ko-KR"
    case english = "en-US"
    case japanese = "ja-JP"
    case chinese = "zh-CN"
    case spanish = "es-ES"
    case french = "fr-FR"
    case german = "de-DE"
    case auto = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .korean: return "🇰🇷 한국어 (Korean)"
        case .english: return "🇺🇸 English (US)"
        case .japanese: return "🇯🇵 日本語 (Japanese)"
        case .chinese: return "🇨🇳 中文 (Chinese)"
        case .spanish: return "🇪🇸 Español (Spanish)"
        case .french: return "🇫🇷 Français (French)"
        case .german: return "🇩🇪 Deutsch (German)"
        case .auto: return "🌐 한국어 인식 + 언어 표시"
        }
    }

    public var locale: Locale {
        if self == .auto {
            return Locale(identifier: "ko-KR")
        }
        return Locale(identifier: rawValue)
    }
}

@MainActor
public final class SpeechTranscriptionService: ObservableObject {
    public static let shared = SpeechTranscriptionService()

    // MARK: - Published State
    @Published public private(set) var isTranscribing: Bool = false
    @Published public private(set) var isStarting: Bool = false
    @Published public private(set) var currentLiveText: String = ""
    @Published public private(set) var segments: [TranscriptionSegment] = []
    @Published public private(set) var detectedLanguageDisplayName: String = ""
    @Published public private(set) var selectedLocale: SupportedLocale = .korean
    @Published public var errorMessage: String? = nil
    @Published public private(set) var speechAuthorization: SFSpeechRecognizerAuthorizationStatus
    @Published public private(set) var microphoneAuthorization: AVAuthorizationStatus

    /// Without this permission only languages that macOS can recognize on this Mac are available.
    /// With it, macOS may send the recorded audio to Apple for the other languages.
    @Published public var allowsServerRecognition: Bool {
        didSet { UserDefaults.standard.set(allowsServerRecognition, forKey: Self.serverRecognitionKey) }
    }
    /// Where the current recording is recognized; nil when not recording.
    @Published public private(set) var recognizesOnDevice: Bool? = nil

    // MARK: - Speakers
    @Published public private(set) var currentSpeakerId: Int = 1
    @Published public private(set) var speakerNames: [Int: String] = [1: "화자 1", 2: "화자 2", 3: "화자 3"]
    @Published public private(set) var pitchProfiles: [Int: SpeakerPitchProfile] = [
        1: SpeakerPitchProfile(id: 1, averagePitchHz: 125),
        2: SpeakerPitchProfile(id: 2, averagePitchHz: 215),
        3: SpeakerPitchProfile(id: 3, averagePitchHz: 170)
    ]
    @Published public private(set) var currentLivePitchHz: Float = 0.0
    @Published public var switchesSpeakerByPitch: Bool = true

    // MARK: - Private
    private static let serverRecognitionKey = "allows_server_recognition"
    private static let commitPauseSeconds = 1.2

    private weak var audioEngine: AudioWaveformEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var session = RecognitionSession()
    private var restartPolicy = RestartPolicy()
    private let languageRecognizer = NLLanguageRecognizer()
    private var lastSpeechTime: Date = Date()
    private var silenceCheckTimer: Timer?

    public init() {
        speechAuthorization = SFSpeechRecognizer.authorizationStatus()
        microphoneAuthorization = AVCaptureDevice.authorizationStatus(for: .audio)
        allowsServerRecognition = UserDefaults.standard.bool(forKey: Self.serverRecognitionKey)
        updateLanguageDisplay()
    }

    private func updateLanguageDisplay() {
        detectedLanguageDisplayName = selectedLocale.displayName
    }

    public func setLocale(_ newLocale: SupportedLocale) {
        guard selectedLocale != newLocale else { return }
        selectedLocale = newLocale
        updateLanguageDisplay()
        if isTranscribing {
            apply(session.close(expectingFinal: false))
            restartRecognition()
        }
    }

    // MARK: - Permissions
    public func refreshAuthorization() {
        speechAuthorization = SFSpeechRecognizer.authorizationStatus()
        microphoneAuthorization = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private func requestPermissions() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await Self.requestSpeechAuthorization()
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        refreshAuthorization()
        return speechAuthorization == .authorized && microphoneAuthorization == .authorized
    }

    /// Outside the main actor, because the system answers on a queue of its own.
    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    // MARK: - Start
    public func startTranscription(audioEngine: AudioWaveformEngine) async throws {
        // Waiting for a permission can take minutes; a second click must not start a second recording.
        guard !isTranscribing, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        guard await requestPermissions() else {
            errorMessage = "마이크와 음성 인식 권한이 모두 필요합니다. 시스템 설정 > 개인정보 보호 및 보안에서 허용해 주세요."
            return
        }

        audioEngine.stop()
        self.audioEngine = audioEngine
        errorMessage = nil
        restartPolicy.reset()
        lastSpeechTime = Date()

        audioEngine.onAcousticFeatures = { [weak self] in self?.processAcousticFeatures($0) }
        audioEngine.onInterrupted = { [weak self] message in
            self?.stopTranscription()
            self?.errorMessage = message
        }

        do {
            try startRecognitionTask()
            try audioEngine.start()
        } catch {
            endRecognition(cancel: true)
            detachAudioEngine()
            throw error
        }
        isTranscribing = true

        silenceCheckTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.commitAfterPause() }
        }
    }

    private func startRecognitionTask() throws {
        guard let recognizer = SFSpeechRecognizer(locale: selectedLocale.locale), recognizer.isAvailable else {
            throw Self.error("'\(selectedLocale.displayName)' 음성 인식을 지금 사용할 수 없습니다.")
        }
        let onDevice = recognizer.supportsOnDeviceRecognition
        guard onDevice || allowsServerRecognition else {
            throw Self.error("이 Mac에서는 '\(selectedLocale.displayName)' 음성을 기기 안에서 인식할 수 없습니다. "
                + "Apple 서버로 음성을 보내도 괜찮다면 설정에서 허용하세요.")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = onDevice
        recognizesOnDevice = onDevice

        let number = session.startTask()
        recognitionRequest = request
        recognitionTask = Self.recognize(request, with: recognizer) { [weak self] text, isFinal, failed in
            Task { @MainActor [weak self] in
                self?.handleResult(task: number, text: text, isFinal: isFinal, failed: failed)
            }
        }
        audioEngine?.setRecognitionRequest(request)
    }

    /// Outside the main actor: Speech may call the handler on any queue.
    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        with recognizer: SFSpeechRecognizer,
        handler: @escaping @Sendable (_ text: String?, _ isFinal: Bool, _ failure: String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error?.localizedDescription)
        }
    }

    private func handleResult(task: Int, text: String?, isFinal: Bool, failed: String?) {
        let isCurrent = task == session.currentTask
        if let text {
            apply(session.receive(task: task, text: text, isFinal: isFinal))
            if isCurrent && !text.isEmpty {
                lastSpeechTime = Date()
                restartPolicy.reset()
                if selectedLocale == .auto {
                    detectedLanguageDisplayName = languageName(of: text)
                }
            }
        }

        guard isCurrent, isTranscribing, isFinal || failed != nil else { return }
        // A task ends after about a minute, or with an error when nobody speaks. The recording goes
        // on, so recognition has to go on as well, or the text would silently stop.
        apply(session.close(expectingFinal: false))
        if failed == nil || restartPolicy.shouldRestart(at: ProcessInfo.processInfo.systemUptime) {
            restartRecognition()
        } else {
            stopTranscription()
            errorMessage = "음성 인식이 계속 실패해 녹음을 멈췄습니다: \(failed ?? "")"
        }
    }

    private func restartRecognition() {
        endRecognition(cancel: true)
        do {
            try startRecognitionTask()
        } catch {
            stopTranscription()
            errorMessage = error.localizedDescription
        }
    }

    private func endRecognition(cancel: Bool) {
        audioEngine?.setRecognitionRequest(nil)
        recognitionRequest?.endAudio()
        if cancel { recognitionTask?.cancel() }
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func detachAudioEngine() {
        audioEngine?.stop()
        audioEngine?.onAcousticFeatures = nil
        audioEngine?.onInterrupted = nil
        audioEngine = nil
        recognizesOnDevice = nil
    }

    private func commitAfterPause() {
        guard isTranscribing, !session.liveText.isEmpty,
              Date().timeIntervalSince(lastSpeechTime) > Self.commitPauseSeconds else { return }
        finishTurn()
    }

    /// Commits the live text and continues with a new task, which starts with empty text.
    private func finishTurn() {
        guard !session.liveText.isEmpty else { return }
        apply(session.close(expectingFinal: false))
        if isTranscribing { restartRecognition() }
    }

    // MARK: - Stop
    public func stopTranscription() {
        guard isTranscribing else { return }
        isTranscribing = false
        silenceCheckTimer?.invalidate()
        silenceCheckTimer = nil

        // The text is kept at once; the recognizer may still correct it with its final result.
        apply(session.close(expectingFinal: true))
        endRecognition(cancel: false)
        detachAudioEngine()
        currentLivePitchHz = 0.0
        updateLanguageDisplay()
    }

    public func clearTranscript() {
        session.clear()
        segments.removeAll()
        currentLiveText = ""
        errorMessage = nil
        if isTranscribing { restartRecognition() }
    }

    // MARK: - Speakers
    private func processAcousticFeatures(_ features: AcousticVoiceFeatures) {
        guard isTranscribing, features.pitchHz > 60.0 else { return }
        currentLivePitchHz = features.pitchHz
        guard features.isVoiceActive else { return }

        // Decide who speaks before the pitch is added to that speaker's average.
        if switchesSpeakerByPitch,
           let next = PitchSpeakerMatcher.nextSpeaker(
               current: currentSpeakerId,
               averagePitchHz: pitchProfiles.mapValues(\.averagePitchHz),
               pitchHz: features.pitchHz,
               pauseSeconds: Date().timeIntervalSince(lastSpeechTime)
           ) {
            finishTurn()
            currentSpeakerId = next
        }
        if var profile = pitchProfiles[currentSpeakerId] {
            profile.averagePitchHz = profile.averagePitchHz * 0.94 + features.pitchHz * 0.06
            profile.sampleCount += 1
            pitchProfiles[currentSpeakerId] = profile
        }
    }

    public func selectSpeaker(id: Int) {
        guard id != currentSpeakerId else { return }
        finishTurn()
        currentSpeakerId = id
    }

    public func renameSpeaker(id: Int, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { speakerNames[id] = TranscriptFormat.cleanName(trimmed) }
    }

    // MARK: - Segments
    private func apply(_ changes: [RecognitionSession.Change]) {
        for change in changes {
            switch change {
            case .commit(let id, let text):
                let profile = pitchProfiles[currentSpeakerId]
                segments.append(TranscriptionSegment(
                    id: id,
                    text: text,
                    speakerId: currentSpeakerId,
                    speakerName: speakerNames[currentSpeakerId] ?? "화자 \(currentSpeakerId)",
                    detectedLanguage: languageName(of: text),
                    // Only a measured pitch; the starting values are not a measurement.
                    speakerPitchHz: (profile?.sampleCount ?? 0) > 0 ? profile?.averagePitchHz : nil
                ))
            case .replace(let id, let text):
                if let index = segments.firstIndex(where: { $0.id == id }) {
                    segments[index].text = text
                }
            }
        }
        currentLiveText = session.liveText
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "SpeechTranscriptionService", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Language label
    /// Names the language of a text by its script, and for Latin letters by `NLLanguageRecognizer`.
    private func languageName(of text: String) -> String {
        var hangulCount = 0
        var latinCount = 0
        var kanaCount = 0
        var cjkCount = 0

        for scalar in text.unicodeScalars {
            let val = scalar.value
            if (val >= 0xAC00 && val <= 0xD7AF) || (val >= 0x1100 && val <= 0x11FF) || (val >= 0x3130 && val <= 0x318F) {
                hangulCount += 1
            } else if (val >= 0x3040 && val <= 0x309F) || (val >= 0x30A0 && val <= 0x30FF) {
                kanaCount += 1
            } else if (val >= 0x4E00 && val <= 0x9FFF) {
                cjkCount += 1
            } else if (val >= 0x0041 && val <= 0x005A) || (val >= 0x0061 && val <= 0x007A) {
                latinCount += 1
            }
        }

        let total = hangulCount + latinCount + kanaCount + cjkCount
        guard total > 0 else { return "언어 미상" }

        if kanaCount > 0 {
            return "日本語"
        }
        if cjkCount >= 2 && hangulCount == 0 && latinCount == 0 {
            return "中文"
        }

        // Bilingual / Code-switching check (Korean + English technical terms mixed)
        if hangulCount >= 2 && latinCount >= 2 {
            return "한국어/영어 혼용"
        }

        if hangulCount >= 1 {
            return "한국어"
        }

        if latinCount >= 3 {
            languageRecognizer.reset()
            languageRecognizer.processString(text)
            if let dominant = languageRecognizer.dominantLanguage {
                let code = dominant.rawValue
                return localizedLanguageName(for: code)
            }
            return "English"
        }

        return "한국어"
    }

    private func localizedLanguageName(for code: String) -> String {
        switch code {
        case "ko": return "한국어"
        case "en": return "English"
        case "ja": return "日本語"
        case "zh", "zh-Hans", "zh-Hant": return "中文"
        case "es": return "Español"
        case "fr": return "Français"
        case "de": return "Deutsch"
        case "it": return "Italiano"
        case "ru": return "Русский"
        default:
            let locale = Locale(identifier: code)
            let name = locale.localizedString(forIdentifier: code) ?? code
            return "\(name)"
        }
    }
}

import Foundation
import Combine

public enum SummarizerEngine: String, CaseIterable, Identifiable, Sendable {
    case onDevice = "기기 내 문장 추출"
    case geminiFlashLite = "Gemini Flash-Lite (Google 서버)"
    case geminiFlash = "Gemini Flash (Google 서버)"

    public var id: String { rawValue }

    /// nil for the engine that needs neither a key nor a connection.
    public var geminiModel: String? {
        switch self {
        case .onDevice: return nil
        case .geminiFlashLite: return "gemini-flash-lite-latest"
        case .geminiFlash: return "gemini-flash-latest"
        }
    }
}

public struct TokenUsageInfo: Sendable {
    public let promptTokens: Int
    public let outputTokens: Int
    public let totalTokens: Int
}

@MainActor
public final class SummarizationService: ObservableObject {
    public static let shared = SummarizationService()

    /// Starts with the engine that sends nothing; Gemini has to be chosen.
    @Published public var selectedEngine: SummarizerEngine = .onDevice
    /// Stored unencrypted in the preferences of this app.
    @Published public var geminiApiKey: String = "" {
        didSet {
            guard geminiApiKey != oldValue else { return }
            isKeyFromEnvironment = false
            UserDefaults.standard.set(geminiApiKey, forKey: Self.keyName)
        }
    }
    @Published public private(set) var isKeyFromEnvironment: Bool = false
    @Published public private(set) var isSummarizing: Bool = false
    @Published public private(set) var currentSummary: String? = nil
    @Published public private(set) var lastTokenUsage: TokenUsageInfo? = nil
    @Published public private(set) var sessionTotalTokens: Int = 0
    @Published public var errorMessage: String? = nil

    private static let keyName = "gemini_api_key"

    public init() {
        // A key typed in by the user wins over one from the environment.
        if let saved = UserDefaults.standard.string(forKey: Self.keyName), !saved.isEmpty {
            geminiApiKey = saved
        } else if let key = Self.keyFromEnvironment() {
            geminiApiKey = key
            isKeyFromEnvironment = true
        }
    }

    /// `GEMINI_API_KEY` from the environment or from a `.env` file in the working directory, for
    /// runs from Xcode or a terminal. The app bundle is not searched: a key in there would be given
    /// to everyone who gets the app.
    private static func keyFromEnvironment() -> String? {
        if let key = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !key.isEmpty { return key }
        let path = FileManager.default.currentDirectoryPath + "/.env"
        return (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(GeminiRequest.key(inEnvironmentFile:))
    }

    public func summarize(transcript: String, languageHint: String? = nil) async {
        guard !isSummarizing else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            errorMessage = "요약할 텍스트가 없습니다."
            return
        }

        isSummarizing = true
        errorMessage = nil
        defer { isSummarizing = false }

        guard let model = selectedEngine.geminiModel else {
            currentSummary = await Task.detached(priority: .userInitiated) {
                LocalSummarizer.summarize(text, languageHint: languageHint).markdown
            }.value
            return
        }

        do {
            let request = try GeminiRequest.make(
                transcript: text, model: model, apiKey: geminiApiKey, languageHint: languageHint)
            let (data, response) = try await URLSession.shared.data(for: request)
            let answer = try GeminiRequest.parse(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)

            currentSummary = answer.text + (answer.isTruncated ? "\n\n**길이 제한 때문에 요약이 중간에서 끊겼습니다.**" : "")
            lastTokenUsage = TokenUsageInfo(
                promptTokens: answer.promptTokens, outputTokens: answer.outputTokens, totalTokens: answer.totalTokens)
            sessionTotalTokens += answer.totalTokens
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

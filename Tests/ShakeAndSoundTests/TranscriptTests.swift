import Foundation
import Testing
@testable import ShakeAndSoundCore

@Suite("Transcript handling")
struct TranscriptTests {
    private func texts(_ changes: [RecognitionSession.Change]) -> [String] {
        changes.map {
            switch $0 {
            case .commit(_, let text): return "+" + text
            case .replace(_, let text): return "=" + text
            }
        }
    }

    @Test("Text committed after a pause is not repeated by later results")
    func committedTextIsNotRepeated() {
        var session = RecognitionSession()
        let first = session.startTask()
        #expect(session.receive(task: first, text: "안녕하세요 여러분", isFinal: false).isEmpty)
        #expect(texts(session.close(expectingFinal: false)) == ["+안녕하세요 여러분"])

        let second = session.startTask()
        // A late result of the first task still contains the committed text.
        #expect(session.receive(task: first, text: "안녕하세요 여러분 오늘은", isFinal: false).isEmpty)
        #expect(session.liveText.isEmpty)
        _ = session.receive(task: second, text: "오늘은 회의입니다", isFinal: false)
        #expect(texts(session.close(expectingFinal: false)) == ["+오늘은 회의입니다"])
    }

    @Test("After stopping, the final result corrects the last segment once")
    func finalResultReplacesLastSegment() throws {
        var session = RecognitionSession()
        let task = session.startTask()
        _ = session.receive(task: task, text: "see you tomorow", isFinal: false)
        let closed = session.close(expectingFinal: true)
        guard case .commit(let id, _) = try #require(closed.first) else { Issue.record("no commit"); return }
        #expect(session.receive(task: task, text: "See you tomorrow at nine", isFinal: true)
            == [.replace(id: id, text: "See you tomorrow at nine")])
        #expect(session.receive(task: task, text: "again", isFinal: true).isEmpty)
        #expect(session.liveText.isEmpty)
    }

    @Test("Text survives a recognizer that starts over within one task")
    func recognizerStartsOver() {
        var session = RecognitionSession()
        let task = session.startTask()
        _ = session.receive(task: task, text: "The first sentence is quite long", isFinal: false)
        #expect(texts(session.receive(task: task, text: "Now", isFinal: false)) == ["+The first sentence is quite long"])
        #expect(texts(session.receive(task: task, text: "Now the second", isFinal: true)) == ["+Now the second"])
    }

    @Test("A shorter or corrected partial result is not mistaken for a new sentence")
    func correctionIsNotANewSentence() {
        #expect(!RecognitionSession.startsOver(from: "I would like to go home", to: "I would like"))
        #expect(!RecognitionSession.startsOver(from: "I would like to go home", to: "I wood like to go home now"))
        #expect(!RecognitionSession.startsOver(from: "hello", to: "yes"))
    }

    @Test("An empty final result keeps what was heard, and clearing drops late results")
    func emptyFinalAndClear() {
        var session = RecognitionSession()
        var task = session.startTask()
        _ = session.receive(task: task, text: "keep me", isFinal: false)
        #expect(texts(session.receive(task: task, text: "", isFinal: true)) == ["+keep me"])
        task = session.startTask()
        _ = session.receive(task: task, text: "secret", isFinal: false)
        _ = session.close(expectingFinal: true)
        session.clear()
        #expect(session.receive(task: task, text: "secret", isFinal: true).isEmpty)
        #expect(session.liveText.isEmpty)
    }

    @Test("Restarts are allowed now and then but not in a tight loop")
    func restartPolicy() {
        var policy = RestartPolicy(limit: 3, interval: 10)
        #expect([0.0, 1, 2, 3].map { policy.shouldRestart(at: $0) } == [true, true, true, false])
        policy.reset()
        #expect(stride(from: 0.0, to: 600.0, by: 5.0).allSatisfy { policy.shouldRestart(at: $0) })
    }

    @Test("Speaker suggestion needs a pause, a near match and a clear difference")
    func speakerMatching() {
        let averages: [Int: Float] = [1: 125, 2: 215, 3: 170]
        func next(_ pitch: Float, pause: Double = 1.0, current: Int = 1) -> Int? {
            PitchSpeakerMatcher.nextSpeaker(current: current, averagePitchHz: averages, pitchHz: pitch, pauseSeconds: pause)
        }
        #expect(next(212) == 2)
        #expect(next(172) == 3)
        #expect(next(212, pause: 0.2) == nil)
        #expect(next(130) == nil)
        #expect(next(300) == nil)
        #expect(next(.nan) == nil)
        #expect(next(0) == nil)
    }

    private func segment(_ text: String, speaker: String = "화자 1", pitch: Float? = 124.6) -> TranscriptionSegment {
        TranscriptionSegment(timestamp: Date(timeIntervalSince1970: 45_296), text: text, speakerName: speaker,
                             detectedLanguage: "한국어", speakerPitchHz: pitch)
    }

    @Test("Rendered transcript shows the time of day and can be read back")
    func renderAndParse() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let one = segment("첫 번째 말")
        #expect(TranscriptFormat.render(one, timeZone: utc) == "[화자 1 · 124 Hz · 한국어] 12:34:56\n첫 번째 말")
        let hostile = segment("[note] a\n10:00 b", speaker: "A] [B · C\nD", pitch: .infinity)
        let turns = TranscriptFormat.turns(in: TranscriptFormat.render([one, hostile], timeZone: utc))
        #expect(turns.first == .init(speaker: "화자 1", text: "첫 번째 말"))
        // The header of the second segment has no text of its own: the text begins with a tag.
        #expect(turns.count == 2)
        #expect(turns.last == .init(speaker: "note", text: "a\n10:00 b"))
        #expect(TranscriptFormat.turns(in: "plain text\nsecond line") == [.init(speaker: nil, text: "plain text\nsecond line")])
        #expect(TranscriptFormat.turns(in: "[Anna] Hello") == [.init(speaker: "Anna", text: "Hello")])
        #expect(TranscriptFormat.turns(in: "").isEmpty)
        #expect(TranscriptFormat.turns(in: "[\n[]\n]").count == 1)
    }

    @Test("Speech after an edit is appended; the edit is kept; an emptied text stays empty")
    func draft() {
        let one = segment("one"), two = segment("two")
        var draft = TranscriptDraft(text: TranscriptFormat.render([one]), segments: [one])
        draft.edit("my own words")
        draft.reconcile(with: [one])
        #expect(draft.text == "my own words")
        draft.reconcile(with: [one, two])
        #expect(draft.text == "my own words\n\n" + TranscriptFormat.render(two))

        var corrected = two
        corrected.text = "two, corrected"
        draft.reconcile(with: [one, corrected])
        #expect(draft.text == "my own words\n\n" + TranscriptFormat.render(corrected))

        draft.edit("")
        draft.reconcile(with: [one, corrected])
        #expect(draft.text.isEmpty)
    }
}

@Suite("Summaries")
struct SummaryTests {
    private let transcript = """
    [화자 1 · 124 Hz · English] 12:34:56
    The budget meeting starts today. We discuss the budget for travel. Lunch was nice.

    [화자 2 · 210 Hz · English] 12:35:10
    The travel budget is too small. I agree with the plan.
    """

    @Test("Speakers are listed with what they said, not with the time of day")
    func speakerBreakdown() {
        let summary = LocalSummarizer.summarize(transcript)
        #expect(summary.speakers.map(\.name) == ["화자 1", "화자 2"])
        #expect(summary.speakers.first?.utterances.first?.hasPrefix("The budget meeting starts today.") == true)
        #expect(!summary.markdown.contains("12:34"))
        #expect(!summary.markdown.contains("Hz"))
    }

    @Test("Counts and keywords only cover spoken words; key sentences keep their order")
    func countsAndKeywords() {
        let summary = LocalSummarizer.summarize(transcript)
        // 5 + 6 + 3 words by speaker 1 and 6 + 5 by speaker 2.
        #expect(summary.wordCount == 25)
        #expect(summary.sentenceCount == 5)
        #expect(Array(summary.keywords.prefix(2)) == ["budget", "travel"])
        #expect(summary.keySentences == [
            "The budget meeting starts today.",
            "We discuss the budget for travel.",
            "The travel budget is too small."
        ])
        #expect(LocalSummarizer.summarize(transcript) == summary)
    }

    @Test("No mood is claimed for a language without a sentiment model")
    func sentimentSupport() {
        let korean = LocalSummarizer.summarize("오늘 회의는 정말 끔찍했습니다. 모두가 화가 났습니다.")
        #expect(korean.sentiment == nil)
        #expect(!korean.markdown.contains("중립"))
    }

    @Test("Empty and odd input does not crash the summary")
    func oddInput() {
        #expect(LocalSummarizer.summarize("").wordCount == 0)
        #expect(LocalSummarizer.summarize("...").keywords.isEmpty)
        #expect(LocalSummarizer.summarize(String(repeating: "a", count: 20_000)).sentenceCount == 1)
        #expect(LocalSummarizer.summarize("[]] [[ \u{0}").keySentences.count <= 1)
    }

    @Test("The API key travels in a header and never in the URL")
    func keyIsNotInURL() throws {
        let request = try GeminiRequest.make(transcript: "hi \"there\"\n", model: "gemini-flash-latest", apiKey: " k-123&x=y ", languageHint: nil)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-flash-latest:generateContent")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "k-123&x=y")
        let body = try #require(request.httpBody)
        #expect(!String(decoding: body, as: UTF8.self).contains("k-123"))
        #expect(throws: GeminiRequest.Failure.missingKey) {
            try GeminiRequest.make(transcript: "a", model: "m", apiKey: " \n", languageHint: nil)
        }
        #expect(throws: GeminiRequest.Failure.malformedKey) {
            try GeminiRequest.make(transcript: "a", model: "m", apiKey: "a\nInjected: b", languageHint: nil)
        }
    }

    private func parse(_ json: String, status: Int = 200) throws -> GeminiRequest.Answer {
        try GeminiRequest.parse(data: Data(json.utf8), status: status)
    }

    @Test("All parts of an answer are used, thoughts are left out, truncation is reported")
    func answerParts() throws {
        let answer = try parse("""
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"plan","thought":true},{"text":"A"},{"text":"B"}]}}],
         "usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":40}}
        """)
        #expect(answer == .init(text: "AB", isTruncated: true, promptTokens: 10, outputTokens: 5, totalTokens: 40))
    }

    @Test("Refusals and errors give a short, truthful message")
    func answerFailures() {
        #expect(throws: GeminiRequest.Failure.blocked(reason: "SAFETY")) { try parse(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#) }
        #expect(throws: GeminiRequest.Failure.emptyAnswer(reason: "MAX_TOKENS")) { try parse(#"{"candidates":[{"finishReason":"MAX_TOKENS"}]}"#) }
        #expect(throws: GeminiRequest.Failure.unreadableAnswer) { try parse("<html>") }
        #expect(throws: GeminiRequest.Failure.http(status: 400, message: "API key not valid")) {
            try parse(#"{"error":{"code":400,"message":"API key not valid","details":[1]}}"#, status: 400)
        }
        #expect(throws: GeminiRequest.Failure.http(status: 502, message: nil)) { try parse("<html>Bad gateway</html>", status: 502) }
    }

    @Test("The key is read from a .env file")
    func environmentFile() {
        #expect(GeminiRequest.key(inEnvironmentFile: "# GEMINI_API_KEY=no\nOTHER=1\nexport GEMINI_API_KEY = \"abc=\"\n") == "abc=")
        #expect(GeminiRequest.key(inEnvironmentFile: "GEMINI_API_KEY=\nMY_GEMINI_API_KEY=x") == nil)
    }
}

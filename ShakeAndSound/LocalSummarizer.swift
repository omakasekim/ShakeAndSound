import Foundation
import NaturalLanguage

/// Extractive summary made on this Mac: it picks existing sentences, counts words and lists
/// keywords. It does not write new text and sends nothing over the network.
nonisolated public enum LocalSummarizer {
    public struct Summary: Equatable, Sendable {
        public let keySentences: [String]
        public let keywords: [String]
        public let speakers: [SpeakerExcerpt]
        public let wordCount: Int
        public let sentenceCount: Int
        /// -1 ... 1, or nil if macOS has no sentiment model for the language of the text.
        public let sentiment: Double?
        public let markdown: String
    }

    public struct SpeakerExcerpt: Equatable, Sendable {
        public let name: String
        public let utterances: [String]
    }

    private static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "in", "on", "at", "to", "for", "of", "with", "is", "was", "are", "were",
        "it", "this", "that", "we", "you", "he", "she", "they", "be", "as", "so", "do", "not", "have", "has", "will",
        "이", "그", "저", "것", "수", "등", "및", "를", "을", "에", "의", "로", "으로", "에서", "하고", "하다", "있다",
        "되다", "하는", "있는", "그리고", "그래서", "하지만"
    ]

    public static func summarize(_ transcript: String, languageHint: String? = nil) -> Summary {
        let turns = TranscriptFormat.turns(in: transcript)
        let sentences = turns.flatMap { split($0.text, by: .sentence) }
        let words = turns.flatMap { split($0.text, by: .word) }.map { $0.lowercased() }

        var counts: [String: Int] = [:]
        var firstUse: [String: Int] = [:]
        for (index, word) in words.enumerated() where word.count >= 2 && !stopWords.contains(word) {
            counts[word, default: 0] += 1
            if firstUse[word] == nil { firstUse[word] = index }
        }
        // Equal counts are ordered by first use; the order must not depend on hashing.
        let keywords = counts.keys
            .sorted { (counts[$0]!, firstUse[$1]!) > (counts[$1]!, firstUse[$0]!) }
            .prefix(6)
            .map { $0 }

        let keySentences: [String]
        if sentences.count <= 3 {
            keySentences = sentences
        } else {
            let scores = sentences.map { sentence -> Int in
                let present = Set(split(sentence, by: .word).map { $0.lowercased() })
                return keywords.reduce(0) { $0 + (present.contains($1) ? counts[$1]! : 0) }
            }
            keySentences = sentences.indices
                .sorted { (scores[$0], $1) > (scores[$1], $0) }
                .prefix(3)
                .sorted()
                .map { sentences[$0] }
        }

        var speakers: [SpeakerExcerpt] = []
        for turn in turns {
            guard let name = turn.speaker else { continue }
            if let index = speakers.firstIndex(where: { $0.name == name }) {
                let old = speakers[index]
                speakers[index] = SpeakerExcerpt(name: name, utterances: old.utterances + [turn.text])
            } else {
                speakers.append(SpeakerExcerpt(name: name, utterances: [turn.text]))
            }
        }

        let sentiment = sentimentScore(turns.map(\.text).joined(separator: "\n"))
        return Summary(
            keySentences: keySentences,
            keywords: keywords,
            speakers: speakers,
            wordCount: words.count,
            sentenceCount: sentences.count,
            sentiment: sentiment,
            markdown: markdown(
                keySentences: keySentences, keywords: keywords, speakers: speakers, wordCount: words.count,
                sentenceCount: sentences.count, sentiment: sentiment, languageHint: languageHint
            )
        )
    }

    public static func describe(sentiment: Double?) -> String {
        guard let sentiment else { return "이 언어는 감정 분석을 지원하지 않음" }
        let score = String(format: "%+.1f", sentiment)
        if sentiment > 0.2 { return "긍정적 (\(score), 범위 -1~+1)" }
        if sentiment < -0.2 { return "부정적 (\(score), 범위 -1~+1)" }
        return "중립적 (\(score), 범위 -1~+1)"
    }

    private static func split(_ text: String, by unit: NLTokenUnit) -> [String] {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).compactMap {
            let token = text[$0].trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }
    }

    private static func sentimentScore(_ text: String) -> Double? {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text),
              NLTagger.availableTagSchemes(for: .paragraph, language: language).contains(.sentimentScore) else {
            return nil
        }
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        tagger.string = text
        tagger.setLanguage(language, range: text.startIndex..<text.endIndex)

        // Paragraph scores, weighted by length: one tag only covers the first paragraph.
        var sum = 0.0
        var weight = 0.0
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .paragraph, scheme: .sentimentScore) { tag, range in
            if let value = tag.flatMap({ Double($0.rawValue) }) {
                let length = Double(text.distance(from: range.lowerBound, to: range.upperBound))
                sum += value * length
                weight += length
            }
            return true
        }
        return weight > 0.0 ? sum / weight : nil
    }

    private static func markdown(
        keySentences: [String], keywords: [String], speakers: [SpeakerExcerpt], wordCount: Int,
        sentenceCount: Int, sentiment: Double?, languageHint: String?
    ) -> String {
        func oneLine(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).joined(separator: " ")
        }

        var md = "### 핵심 문장\n"
        for sentence in keySentences { md += "- \(oneLine(sentence))\n" }

        if !speakers.isEmpty {
            md += "\n### 화자별 발언\n"
            for speaker in speakers {
                let sample = speaker.utterances.prefix(2).map(oneLine).joined(separator: " / ")
                let more = speaker.utterances.count > 2 ? " (외 \(speaker.utterances.count - 2)건)" : ""
                md += "- **\(speaker.name)**: \(sample)\(more)\n"
            }
        }

        md += "\n### 자주 나온 단어\n"
        md += keywords.isEmpty ? "없음\n" : keywords.map { "`\($0)`" }.joined(separator: " ") + "\n"

        md += "\n### 텍스트 통계\n"
        md += "- **단어 / 문장**: \(wordCount)개 / \(sentenceCount)개\n"
        md += "- **어조**: \(describe(sentiment: sentiment))\n"
        if let languageHint { md += "- **언어**: \(languageHint)\n" }
        md += "\n전사문에서 문장을 골라낸 요약입니다. 이 Mac에서만 처리되었습니다."
        return md
    }
}

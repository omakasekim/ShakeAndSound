import Foundation

nonisolated public struct TranscriptionSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public var text: String
    public let speakerId: Int
    public let speakerName: String
    public let detectedLanguage: String
    public let speakerPitchHz: Float?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        text: String,
        speakerId: Int = 1,
        speakerName: String = "화자 1",
        detectedLanguage: String = "한국어",
        speakerPitchHz: Float? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.text = text
        self.speakerId = speakerId
        self.speakerName = speakerName
        self.detectedLanguage = detectedLanguage
        self.speakerPitchHz = speakerPitchHz
    }
}

/// Turns the results of consecutive speech recognition tasks into segments without repeating or
/// losing text.
///
/// A recognition task always reports everything it has heard since it started. Every segment
/// therefore belongs to one task: when a segment is closed the caller starts a new task, and
/// results that still arrive from an old one never reach the live text again.
nonisolated public struct RecognitionSession: Sendable {
    public enum Change: Equatable, Sendable {
        /// A finished piece of text; append it as a new segment.
        case commit(id: UUID, text: String)
        /// The final, usually better, text of a segment that was committed earlier.
        case replace(id: UUID, text: String)
    }

    public private(set) var liveText = ""
    public private(set) var currentTask = 0
    private var awaitingFinal: [Int: UUID] = [:]
    private var currentTaskWasSplit = false

    public init() {}

    /// Begins a new task and returns its number, to be passed with each of its results.
    public mutating func startTask() -> Int {
        currentTask += 1
        currentTaskWasSplit = false
        liveText = ""
        return currentTask
    }

    public mutating func receive(task: Int, text: String, isFinal: Bool) -> [Change] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard task == currentTask else {
            guard isFinal, let id = awaitingFinal.removeValue(forKey: task), !text.isEmpty else { return [] }
            return [.replace(id: id, text: text)]
        }

        var changes: [Change] = []
        if !text.isEmpty {
            if Self.startsOver(from: liveText, to: text) {
                // The recognizer dropped what it had reported so far and began a new sentence.
                changes.append(.commit(id: UUID(), text: liveText))
                currentTaskWasSplit = true
            }
            liveText = text
        }
        if isFinal {
            changes += close(expectingFinal: false)
        }
        return changes
    }

    /// Ends the current task and commits its live text. With `expectingFinal`, one final result
    /// of the ended task may still correct the committed text.
    public mutating func close(expectingFinal: Bool) -> [Change] {
        let task = currentTask
        currentTask += 1
        let text = liveText
        liveText = ""
        let split = currentTaskWasSplit
        currentTaskWasSplit = false
        guard !text.isEmpty else { return [] }

        let id = UUID()
        if expectingFinal && !split {
            awaitingFinal[task] = id
        }
        return [.commit(id: id, text: text)]
    }

    /// Forgets everything; results of tasks started before are ignored from now on.
    public mutating func clear() {
        currentTask += 1
        currentTaskWasSplit = false
        liveText = ""
        awaitingFinal.removeAll()
    }

    /// True if `new` is not a longer or corrected version of `old` but a fresh start.
    static func startsOver(from old: String, to new: String) -> Bool {
        let oldLetters = Array(old.lowercased().filter { $0.isLetter || $0.isNumber })
        let newLetters = Array(new.lowercased().filter { $0.isLetter || $0.isNumber })
        guard oldLetters.count >= 8, newLetters.count * 2 <= oldLetters.count else { return false }
        let common = zip(oldLetters, newLetters).prefix { $0 == $1 }.count
        return common * 2 < max(1, newLetters.count)
    }
}

/// Allows a failed recognition task or audio engine to be restarted, but not endlessly.
nonisolated public struct RestartPolicy: Sendable {
    public let limit: Int
    public let interval: TimeInterval
    private var failures: [TimeInterval] = []

    public init(limit: Int = 3, interval: TimeInterval = 10.0) {
        self.limit = limit
        self.interval = interval
    }

    /// Records a failure. Returns false once more than `limit` failures fall within `interval` seconds.
    public mutating func shouldRestart(at time: TimeInterval) -> Bool {
        failures.append(time)
        failures.removeAll { time - $0 > interval }
        return failures.count <= limit
    }

    public mutating func reset() {
        failures.removeAll()
    }
}

/// Suggests who is speaking from the average pitch of each speaker. This only compares one number
/// per speaker; it cannot identify a person.
nonisolated public enum PitchSpeakerMatcher {
    public static let minimumPauseSeconds = 0.75
    public static let minimumDistanceFromCurrentHz: Float = 28.0
    public static let maximumDistanceToMatchHz: Float = 22.0

    /// The speaker to switch to, or nil to stay with the current one.
    public static func nextSpeaker(
        current: Int,
        averagePitchHz: [Int: Float],
        pitchHz: Float,
        pauseSeconds: Double
    ) -> Int? {
        guard pitchHz > 60.0, pauseSeconds > minimumPauseSeconds else { return nil }
        let nearest = averagePitchHz.min {
            let a = abs($0.value - pitchHz), b = abs($1.value - pitchHz)
            return a == b ? $0.key < $1.key : a < b
        }
        guard let nearest, nearest.key != current,
              abs(nearest.value - pitchHz) < maximumDistanceToMatchHz,
              abs((averagePitchHz[current] ?? 0.0) - pitchHz) > minimumDistanceFromCurrentHz else {
            return nil
        }
        return nearest.key
    }
}

/// The text form of a transcript, and the way back for the summarizer.
nonisolated public enum TranscriptFormat {
    public struct Turn: Equatable, Sendable {
        public let speaker: String?
        public let text: String
    }

    public static func render(_ segment: TranscriptionSegment, timeZone: TimeZone = .current) -> String {
        var tags = [cleanName(segment.speakerName)]
        if let pitch = segment.speakerPitchHz, pitch.isFinite, pitch > 0.0, pitch < 100_000.0 {
            tags.append("\(Int(pitch)) Hz")
        }
        tags.append(segment.detectedLanguage)
        return "[\(tags.joined(separator: " · "))] \(clockTime(segment.timestamp, timeZone: timeZone))\n\(segment.text)"
    }

    public static func render(_ segments: [TranscriptionSegment], timeZone: TimeZone = .current) -> String {
        segments.map { render($0, timeZone: timeZone) }.joined(separator: "\n\n")
    }

    public static func clockTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    /// Splits a transcript into turns. Understands the headers written by `render` and lines such
    /// as `[Anna] Hello`; text without a header has no speaker.
    public static func turns(in transcript: String) -> [Turn] {
        var turns: [Turn] = []
        var speaker: String?
        var lines: [String] = []

        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { turns.append(Turn(speaker: speaker, text: text)) }
            lines = []
        }

        for line in transcript.components(separatedBy: .newlines) {
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else {
                lines.append(line)
                continue
            }
            let tag = line[line.index(after: line.startIndex)..<end]
            let name = (tag.components(separatedBy: " · ").first ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                lines.append(line)
                continue
            }
            flush()
            speaker = name
            var rest = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
            if let time = rest.range(of: "^[0-9]{2}:[0-9]{2}:[0-9]{2}", options: .regularExpression) {
                rest = rest[time.upperBound...].trimmingCharacters(in: .whitespaces)
            }
            if !rest.isEmpty { lines.append(rest) }
        }
        flush()
        return turns
    }

    /// Characters with a meaning in the header are not allowed in a name.
    public static func cleanName(_ name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "[]·").union(.newlines))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "?" : cleaned
    }
}

/// The user's own version of the transcript. Text recognized after the first edit is appended to
/// it, so that an edit neither hides new speech nor is overwritten by it.
nonisolated public struct TranscriptDraft: Equatable, Sendable {
    public private(set) var text: String
    private var rendered: [UUID: String]

    public init(text: String, segments: [TranscriptionSegment]) {
        self.text = text
        self.rendered = Dictionary(
            segments.map { ($0.id, TranscriptFormat.render($0)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public mutating func edit(_ newText: String) {
        text = newText
    }

    public mutating func reconcile(with segments: [TranscriptionSegment]) {
        for segment in segments {
            let new = TranscriptFormat.render(segment)
            if let old = rendered[segment.id] {
                // A correction only replaces text that the user has left as it was.
                if old != new, let range = text.range(of: old) {
                    text.replaceSubrange(range, with: new)
                }
            } else {
                text += (text.isEmpty ? "" : "\n\n") + new
            }
            rendered[segment.id] = new
        }
    }
}

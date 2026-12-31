import Foundation

/// A wake phrase checks that we were addressed. It cannot identify a speaker.
/// Only a complete, final, confident turn can reach the workout parser.
struct VoiceTurnGate {
    enum Decision: Equatable {
        case ignore, interrupt, wake, repeatRequest, pause
        case command(String)
    }

    private(set) var openUntil: Date = .distantPast

    mutating func open(at now: Date, duration: TimeInterval = 12) {
        openUntil = now.addingTimeInterval(duration)
    }

    func evaluate(
        _ words: String, final: Bool, confidence: Float, overlapsSpeech: Bool,
        requireWakePhrase: Bool, at now: Date, spokenText: String = "", hasHeadphones: Bool = false
    ) -> Decision {
        let text = Self.trim(words)
        guard !text.isEmpty, text.utf8.count <= 512 else { return .ignore }
        let wake = text.range(
            of: #"^(?:hey[ ,]+(?:atoll|atol|at all|a toll|a tall|at old|otto|idol|toll)|atoll|atol)\b"#,
            options: [.regularExpression, .caseInsensitive]
        )
        var command = wake.map { Self.trim(String(text[$0.upperBound...])) } ?? text
        var key = Self.key(command)
        let stop = ["wait", "stop", "stop talking", "stop speaking", "actually no", "that's not what i meant",
                    "hold on", "shut up", "never mind", "nevermind", "quiet", "be quiet", "cancel"]
        let pause = ["pause voice", "pause listening", "stop listening", "turn off voice", "mute the mic"]
        let correction = ["actually", "make that", "i meant", "that's not"]
            .contains { key == $0 || key.hasPrefix($0 + " ") }
        let interrupt = stop.contains(key) || pause.contains(key) || correction || key.hasPrefix("wait ")
        let addressed = wake != nil || (!requireWakePhrase && now < openUntil)

        // Even a delayed final can contain the speaker's acknowledgement. Don't
        // echo back numbers or a command quoted in a coaching response.
        if overlapsSpeech {
            if Self.isLikelyEcho(text, of: spokenText) {
                return .ignore
            }
            if hasHeadphones {
                if !final {
                    let wordCount = key.split(separator: " ").count
                    if interrupt || wake != nil || wordCount >= 2 { return .interrupt }
                }
                // With headphones there is no speaker→mic echo, so let a finalized
                // non-echo utterance proceed normally instead of silently dropping it.
            } else if wake == nil && !interrupt {
                return .ignore
            }
        }
        if !final {
            if overlapsSpeech && (interrupt || wake != nil) { return .interrupt }
            // Cancel a pending answer to "wait" before synthesis begins.
            return addressed && stop.contains(key) ? .interrupt : .ignore
        }
        if stop.contains(key) { return overlapsSpeech || addressed ? .interrupt : .ignore }
        guard addressed else { return .ignore }
        if ["yeah", "yep", "mm-hmm", "mm hmm", "uh huh", "okay", "ok", "thanks", "thank you"].contains(key) {
            return .ignore
        }
        // A low-confidence wake phrase gets clarification. Unaddressed speech
        // and uncertain ambient noise must never repeatedly prompt the user.
        guard confidence.isFinite, confidence >= 0.35, confidence <= 1 else {
            return wake == nil ? .ignore : .repeatRequest
        }
        if pause.contains(key) { return .pause }
        if command.isEmpty { return wake == nil ? .ignore : .wake }
        if key.hasPrefix("wait ") {
            command = Self.trim(String(command.dropFirst(4)))
            key = Self.key(command)
            guard ["actually ", "make that ", "i meant "].contains(where: key.hasPrefix) else { return .interrupt }
        }
        if Self.needsContinuation(command) { return wake == nil ? .ignore : .repeatRequest }
        return .command(command)
    }

    /// Stable text requests finalisation. A timer never promotes partial words.
    static func endpointDelay(_ words: String) -> Duration {
        let key = key(words)
        if ["stop", "stop talking", "wait", "stop listening", "pause voice"].contains(key) {
            return .milliseconds(180)
        }
        if needsContinuation(words) { return .milliseconds(1750) }
        return .milliseconds(420)
    }

    static func needsContinuation(_ words: String) -> Bool {
        let normalized = key(words)
        let last = normalized.split(separator: " ").last
        return [
            "for", "at", "and", "but", "to", "with", "another", "actually",
            "the", "that", "point", "from", "per", "then", "or", "dropped",
            "drop", "plus", "of", "in", "on", "my", "like", "um", "uh",
            "wait", "let's", "switch", "starting"
        ].contains(last) && !["undo that", "delete that", "forget that", "repeat that"].contains(normalized)
    }

    static func isLikelyEcho(_ heard: String, of spoken: String) -> Bool {
        let heardKey = key(heard)
        let spokenKey = key(spoken)
        guard !heardKey.isEmpty, !spokenKey.isEmpty else { return false }
        if (" " + spokenKey + " ").contains(" " + heardKey + " ") {
            return true
        }
        let heardTokens = heardKey.split(separator: " ").map(String.init)
        guard heardTokens.count >= 4 else { return false }
        let spokenSet = Set(spokenKey.split(separator: " ").map(String.init))
        let matches = heardTokens.filter { spokenSet.contains($0) }.count
        return Double(matches) / Double(heardTokens.count) >= 0.75
    }

    static func isHallucinatedTranscript(_ text: String, prompt: String) -> Bool {
        let normalizedText = key(text)
        guard !normalizedText.isEmpty else { return true }
        let artifacts: Set<String> = [
            "thank you for watching",
            "thanks for watching",
            "please subscribe",
            "like and subscribe",
            "thanks for listening",
            "thank you for listening",
            "subtitles by",
            "subtitles by the amara org community",
            "you"
        ]
        if artifacts.contains(normalizedText) { return true }
        let normalizedPrompt = key(prompt)
        guard !normalizedPrompt.isEmpty else { return false }
        if normalizedText == normalizedPrompt { return true }
        let textTokens = normalizedText.split(separator: " ").map(String.init)
        if textTokens.count >= 4 && (normalizedPrompt.contains(normalizedText) || normalizedText.contains(normalizedPrompt)) {
            return true
        }
        if textTokens.count >= 6 {
            let promptTokens = Set(normalizedPrompt.split(separator: " ").map(String.init))
            let matches = textTokens.filter { promptTokens.contains($0) }.count
            if Double(matches) / Double(textTokens.count) >= 0.75 {
                return true
            }
        }
        return false
    }

    private static func key(_ text: String) -> String {
        trim(text).lowercased().replacingOccurrences(of: "’", with: "'")
            .split { $0.isWhitespace || ",.!?:;…".contains($0) }.joined(separator: " ")
    }

    private static func trim(_ text: String) -> String {
        // Preserve signs and leading decimal points. ".5" must not turn into "5".
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",!?:;…“”\"")))
        while value.last == "." { value.removeLast() }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// SpeechAnalyzer publishes revisions of a region, then its final words. A
/// finalized region can still be only half a command. Accumulate stable regions
/// until a quiet endpoint, and never interpret a suffix after an oversized turn.
struct VoiceTranscript {
    private var stable = ""
    private var volatile = ""
    private(set) var confidence: Float = 1
    private(set) var overflow = false

    var words: String { [stable, volatile].filter { !$0.isEmpty }.joined(separator: " ") }
    var ready: Bool { !overflow && !stable.isEmpty && volatile.isEmpty }
    var isEmpty: Bool { !overflow && stable.isEmpty && volatile.isEmpty }

    mutating func receive(_ segment: String, final: Bool, confidence value: Float) {
        guard !overflow else { return }
        let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        volatile = clean
        if words.utf8.count > 512 {
            stable = ""
            volatile = ""
            overflow = true
            return
        }
        if final {
            if !clean.isEmpty {
                confidence = min(confidence, value.isFinite && value <= 1 ? value : 0)
                stable = words
            }
            volatile = ""
        }
    }
}

/// A rise above the local noise floor delays endpointing when the recognizer
/// hasn't emitted a new word yet. Level alone never opens a conversation.
struct SpeechTail {
    private var floor: Float = 0.008
    private(set) var lastRise: TimeInterval = -.infinity

    mutating func sample(rms: Float, at time: TimeInterval) {
        guard rms.isFinite, rms >= 0 else { return }
        if rms > max(0.006, 2.5 * floor) { lastRise = time }
        floor += (rms - floor) * (rms < floor ? 0.12 : 0.015)
    }

    /// Drives the speech tail from Silero VAD rather than raw RMS noise bursts.
    mutating func sampleVAD(isSpeech: Bool, at time: TimeInterval) {
        guard isSpeech, time.isFinite else { return }
        lastRise = time
    }

    func needsMoreAudio(at time: TimeInterval) -> Bool { time - lastRise < 0.28 }
}

/// Volatile, bounded diagnostics. No utterance, audio or device IDs.
struct VoiceTimings {
    private(set) var samples: [Int] = []

    mutating func add(milliseconds: Int) {
        guard milliseconds >= 0 else { return }
        if samples.count == 128 { samples.removeFirst() }
        samples.append(milliseconds)
    }

    var summary: String? {
        let sorted = samples.sorted()
        guard let worst = sorted.last else { return nil }
        let mid = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        return "median \(median) · p95 \(p95) · max \(worst) ms (\(sorted.count))"
    }
}

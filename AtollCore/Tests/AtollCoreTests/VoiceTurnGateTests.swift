import Foundation
import Testing
@testable import AtollCore

@Suite("Voice activation and turn safety")
struct VoiceTurnGateTests {
    private let now = Date(timeIntervalSince1970: 1234)

    private func evaluate(
        _ text: String, final: Bool = true, confidence: Float = 0.9, speaking: Bool = false,
        strict: Bool = false, elapsed: TimeInterval = 0
    ) -> VoiceTurnGate.Decision {
        var gate = VoiceTurnGate()
        gate.open(at: now)
        return gate.evaluate(text, final: final, confidence: confidence, overlapsSpeech: speaking,
                             requireWakePhrase: strict, at: now.addingTimeInterval(elapsed))
    }

    @Test("Interim words cannot change workout state")
    func partials() {
        for text in ["Hey Atoll, delete the last set", "Finish workout", "70 for twelve", "Pause voice"] {
            #expect(evaluate(text, final: false) == .ignore)
        }
        #expect(VoiceTurnGate.endpointDelay("Eighty kilos for...") > VoiceTurnGate.endpointDelay("Eighty kilos for eight"))
        #expect(evaluate("Hey Atoll switch to...") == .repeatRequest)
        #expect(evaluate("Let’s come back to the...") == .ignore)
        #expect(evaluate("Eighty kilos for... actually, seventy-five for eight.") ==
                .command("Eighty kilos for... actually, seventy-five for eight"))
    }

    @Test("Continued speech delays endpointing while steady noise settles")
    func speechTail() {
        var tail = SpeechTail()
        for index in 0..<100 { tail.sample(rms: 0.04, at: Double(index) / 50) }
        #expect(!tail.needsMoreAudio(at: 2))
        tail.sample(rms: 0.3, at: 2.1)
        #expect(tail.needsMoreAudio(at: 2.3))
        #expect(!tail.needsMoreAudio(at: 2.5))
    }

    @Test("Manual and wake activation followed by a bounded conversation")
    func window() {
        #expect(evaluate("Hey Atoll!") == .wake)
        #expect(evaluate("70 for twelve", elapsed: 11) == .command("70 for twelve"))
        #expect(evaluate("70 for twelve", elapsed: 13) == .ignore)
        #expect(evaluate("Hey, Atoll, 70 for twelve.", elapsed: 45) == .command("70 for twelve"))
        #expect(evaluate("Atoll, undo that.", elapsed: 70) == .command("undo that"))
        #expect(evaluate("My friend Atoll, finish workout", elapsed: 80) == .ignore)
        #expect(evaluate("At all costs", elapsed: 80) == .ignore)
        #expect(evaluate("Same again", strict: true) == .ignore)
        #expect(evaluate("Atoll stop listening", strict: true) == .pause)
        #expect(evaluate("Atoll 70 for twelve", confidence: 0.1) == .repeatRequest)
        #expect(evaluate("Seventy for twelve", confidence: 0) == .ignore)
    }

    @Test("Barge-in silences speech without logging echo, coughing or acknowledgements")
    func interruption() {
        #expect(evaluate("Wait!", final: false, speaking: true) == .interrupt)
        #expect(evaluate("Wait!") == .interrupt)
        #expect(evaluate("Actually", final: false, speaking: true) == .interrupt)
        #expect(evaluate("Make that nine", speaking: true) == .command("Make that nine"))
        for words in ["Yeah", "Mm-hmm", "70 for 12", "Uh huh", "Cough", "Logged, 70 for twelve"] {
            #expect(evaluate(words, speaking: true) == .ignore)
            #expect(evaluate(words, final: false, speaking: true) == .ignore)
        }
    }

    @Test("Revised and finalized speech ranges become one directed turn")
    func streaming() {
        var transcript = VoiceTranscript()
        transcript.receive("Hey, Atoll, 18", final: false, confidence: 0.01)
        #expect(!transcript.ready)
        transcript.receive("Hey, Atoll, eighty kilos for…", final: true, confidence: 0.85)
        #expect(VoiceTurnGate.needsContinuation(transcript.words))
        #expect(evaluate(transcript.words, confidence: transcript.confidence) == .repeatRequest)
        transcript.receive("actually 70", final: false, confidence: 0.3)
        #expect(!transcript.ready)
        transcript.receive("actually, seventy-five for eight.", final: true, confidence: 0.91)
        #expect(transcript.ready)
        #expect(transcript.confidence == 0.85)
        guard case .command(let text) = evaluate(transcript.words, confidence: transcript.confidence,
                                                  strict: true, elapsed: 60) else {
            Issue.record("Expected a final, addressed correction")
            return
        }
        #expect(WorkoutLanguage.parse(text, active: true) == .set(SetInput(weightKg: 75, reps: 8)))
    }

    @Test("No uncertain prefix, overlong utterance or sub-decimal becomes a trusted set")
    func uncertainInput() {
        var transcript = VoiceTranscript()
        transcript.receive("Hey Atoll, 70", final: true, confidence: 0.1)
        transcript.receive("for twelve", final: true, confidence: 1)
        #expect(evaluate(transcript.words, confidence: transcript.confidence) == .repeatRequest)
        transcript.receive(String(repeating: "abc ", count: 160), final: false, confidence: 1)
        transcript.receive("Hey Atoll, 70 for twelve", final: true, confidence: 1)
        #expect(transcript.overflow)
        #expect(!transcript.ready)
        #expect(evaluate(transcript.words) == .ignore)
        for score in [Float.nan, Float.infinity, -1, 1.2] {
            #expect(evaluate("Hey Atoll, 80 for ten", confidence: score) == .repeatRequest)
        }
        for value in [".5 for 10", "-10 for 10", "−8 for 12"] {
            #expect(evaluate("Hey Atoll, " + value) == .command(value))
            #expect(WorkoutLanguage.parse(value, active: true) == nil)
        }
    }

    @Test("Handle an interruption and a correction without logging a quoted prompt")
    func interruptAndCorrect() {
        #expect(evaluate("Actually, no!", speaking: true) == .interrupt)
        #expect(evaluate("Wait, make that 75 kilos", speaking: true) == .command("make that 75 kilos"))
        #expect(evaluate("Wait, did you see the benches?", speaking: true) == .interrupt)
        #expect(evaluate("Actually, 75 kilos", speaking: true, strict: true) == .ignore)
        #expect(evaluate("Stop listening", speaking: true) == .pause)
        #expect(evaluate("Wait", final: false) == .interrupt)
        #expect(evaluate("Wait", final: false, elapsed: 45) == .ignore)
        #expect(evaluate("Actually, 75 kilos", speaking: true, elapsed: 45) == .ignore)
        let gate = VoiceTurnGate()
        for phrase in ["Hey Atoll", "Hey Atoll finish workout"] {
            #expect(gate.evaluate(phrase, final: true, confidence: 1, overlapsSpeech: true,
                                  requireWakePhrase: true, at: now,
                                  spokenText: "You can say Hey Atoll, finish workout.") == .ignore)
        }
    }

    @Test("Latency summary is bounded and keeps tail values")
    func timings() {
        var samples = VoiceTimings()
        samples.add(milliseconds: -12)
        #expect(samples.summary == nil)
        for value in 1...20 { samples.add(milliseconds: 10 * value) }
        #expect(samples.summary == "median 105 · p95 190 · max 200 ms (20)")
        for _ in 1...128 { samples.add(milliseconds: 30) }
        #expect(samples.summary == "median 30 · p95 30 · max 30 ms (128)")
    }

    @Test("Gym hesitations hold for continuation while stop words and complete commands commit fast")
    func hesitationEndpointing() {
        let hesitations = [
            "Eighty kilos for",
            "70 for 10 then",
            "Let's switch to",
            "60 kilos dropped",
            "70 for 10 um",
            "70 for 10 uh",
            "70 for 10 wait",
            "70 for 10 or",
            "80 kilos drop",
            "Starting",
            "Let’s"
        ]
        for phrase in hesitations {
            #expect(VoiceTurnGate.needsContinuation(phrase), "Expected continuation for: \(phrase)")
            #expect(VoiceTurnGate.endpointDelay(phrase) == .milliseconds(1750), "Expected 1750ms for: \(phrase)")
        }

        for complete in ["70 for 12", "undo that", "delete that", "forget that", "repeat that"] {
            #expect(!VoiceTurnGate.needsContinuation(complete), "Did not expect continuation for: \(complete)")
            #expect(VoiceTurnGate.endpointDelay(complete) == .milliseconds(420), "Expected 420ms for: \(complete)")
        }

        for stop in ["wait", "Wait!", "stop", "stop talking", "stop listening", "pause voice"] {
            #expect(VoiceTurnGate.endpointDelay(stop) == .milliseconds(180), "Expected 180ms for: \(stop)")
        }
    }

    @Test("Silero VAD speech tail holds while active and settles after tail window")
    func vadSpeechTail() {
        var tail = SpeechTail()
        tail.sampleVAD(isSpeech: false, at: 1.0)
        #expect(!tail.needsMoreAudio(at: 1.0))

        tail.sampleVAD(isSpeech: true, at: 2.0)
        #expect(tail.needsMoreAudio(at: 2.1))
        tail.sampleVAD(isSpeech: false, at: 2.2)
        #expect(tail.needsMoreAudio(at: 2.25))
        #expect(!tail.needsMoreAudio(at: 2.3))

        tail.sampleVAD(isSpeech: true, at: .nan)
        #expect(tail.lastRise == 2.0)
    }

    @Test("Phonetic wake phrase variants are recognized")
    func phoneticWakeVariants() {
        var gate = VoiceTurnGate()
        let now = Date()
        #expect(gate.evaluate("Hey Atol, 70 for 12", final: true, confidence: 0.85,
                              overlapsSpeech: false, requireWakePhrase: true, at: now) == .command("70 for 12"))
        #expect(gate.evaluate("Hey a tall, skip rest", final: true, confidence: 0.85,
                              overlapsSpeech: false, requireWakePhrase: true, at: now) == .command("skip rest"))
        #expect(gate.evaluate("Hey Otto, finish workout", final: true, confidence: 0.85,
                              overlapsSpeech: false, requireWakePhrase: true, at: now) == .command("finish workout"))
        gate.open(at: now, duration: 25)
        #expect(gate.evaluate("seventy for ten", final: true, confidence: 0.85,
                              overlapsSpeech: false, requireWakePhrase: false, at: now.addingTimeInterval(20)) == .command("seventy for ten"))
    }

    @Test("Headphone barge-in interrupts on non-echo speech while filtering exact TTS echo")
    func headphoneBargeIn() {
        var gate = VoiceTurnGate()
        let now = Date()
        gate.open(at: now, duration: 25)
        let spoken = "Nice one, 70 for 12 locked in, take 90 seconds."
        #expect(gate.evaluate("70 for 12 locked in", final: false, confidence: 0.9,
                              overlapsSpeech: true, requireWakePhrase: false, at: now,
                              spokenText: spoken, hasHeadphones: true) == .ignore)
        #expect(gate.evaluate("switch to cable rows", final: false, confidence: 0.9,
                              overlapsSpeech: true, requireWakePhrase: false, at: now,
                              spokenText: spoken, hasHeadphones: true) == .interrupt)
        #expect(gate.evaluate("switch to cable rows", final: true, confidence: 0.9,
                              overlapsSpeech: true, requireWakePhrase: false, at: now,
                              spokenText: spoken, hasHeadphones: true) == .command("switch to cable rows"))
        #expect(gate.evaluate("hold on", final: false, confidence: 0.9,
                              overlapsSpeech: true, requireWakePhrase: false, at: now,
                              spokenText: spoken, hasHeadphones: false) == .interrupt)
    }

    @Test("Echo detector catches exact and fuzzy speaker echoes without blocking user replies")
    func echoDetection() {
        let prompt = "Got you — how much does each of the three plates weigh, and were they all loaded on one side?"
        #expect(VoiceTurnGate.isLikelyEcho(
            "Got you how much does each of the three plates weigh and were they all loaded on one side",
            of: prompt
        ))
        #expect(VoiceTurnGate.isLikelyEcho("how much does each plate weigh on one side", of: prompt))
        #expect(!VoiceTurnGate.isLikelyEcho("Three plates I told you", of: prompt))
        #expect(!VoiceTurnGate.isLikelyEcho("Yes", of: prompt))
    }

    @Test("Hallucination filter rejects prompt echoes and silence artifacts while keeping gym commands")
    func hallucinationFilter() {
        let oldPrompt = "Atoll, Hey Atoll, lat pulldown, cable row, bench press, incline dumbbell press, shoulder press, barbell squat, deadlift, RDL, biceps curl, triceps pushdown, RIR, RPE, kilos, kg, pounds, reps, partials, assisted, drop set, superset, warm-up, rest, skip rest, finish workout"
        let newPrompt = "Voice log for strength training in English with Atoll. Vocabulary: kg, reps, RIR, RPE, partials, drop set, T-bar row, lat pulldown."

        #expect(VoiceTurnGate.isHallucinatedTranscript(oldPrompt, prompt: oldPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript(oldPrompt.lowercased(), prompt: oldPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript("Hey Atoll, lat pulldown, cable row, bench press", prompt: oldPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript(newPrompt, prompt: newPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript("Voice log for strength training in English", prompt: newPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript("Thank you for watching.", prompt: newPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript("You.", prompt: newPrompt))
        #expect(VoiceTurnGate.isHallucinatedTranscript("   ", prompt: newPrompt))

        for command in [
            "Hey Atoll, lat pulldown",
            "60 kgs 8 reps",
            "Chest press machine",
            "Skip rest",
            "Finish workout",
            "T-bar row 60 kg for 10 reps"
        ] {
            #expect(!VoiceTurnGate.isHallucinatedTranscript(command, prompt: newPrompt), "Should allow: \(command)")
        }
    }
}

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Advisory only. Never pass model output to the workout interpreter.
enum LocalCoach {
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    static func isQuestion(_ turn: String) -> Bool {
        let words = turn.lowercased().replacingOccurrences(of: "’", with: "'")
        return ["what's ", "what about ", "how's ", "is it ", "is this ", "would ", "do you ", "give me a plan",
                "how about ", "are there ", "can you explain ", "and if ", "does ", "help me ", "what ", "why ", "how ", "when ", "which ", "should ", "can i ", "could i ", "am i ", "is my ",
                "have i ", "do i ", "compare ", "suggest ", "explain ", "tell me ", "and what ", "and how "]
            .contains(where: words.hasPrefix)
    }

    static func prompt(question: String, state: WorkoutSessionState, history: [CompletedWorkoutRecord],
                       preferences: WorkoutPreferences, previous: [CoachTurn]) -> String {
        let unit = preferences.weightUnit
        let session = state.activeSession
        let strength = session?.strength
        let current = strength?.currentExercise?.title
        let thisWeek = history.filter { $0.startedAt >= Date.now.addingTimeInterval(-7 * 86400) }
        let sets = thisWeek.flatMap(\.loggedSets)
        let counts = Dictionary(grouping: sets.filter { $0.type != .warmup }, by: \.exerciseTitle)
            .map { "\($0.key) \($0.value.count)" }.sorted().prefix(15).joined(separator: ", ")
        var lines = [
            "Current session: \(session?.title ?? "none"). Unit: \(unit.symbol). Default rest: \(preferences.defaultRestSeconds)s.",
            "Last 7 days, completed sessions: \(thisWeek.count). Non-warmup set entries by exercise: \(counts).",
            "Current exercise: \(current ?? "none"). Next set: \(strength?.progressLabel ?? "none").",
            "Current rest remaining: \(max(0, Int(strength?.phase.restEndsAt?.timeIntervalSinceNow ?? 0)))s."
        ]
        for set in (strength?.loggedSets ?? []).suffix(8) {
            lines.append("Current: \(set.exerciseTitle), \(set.display(unit: unit)).")
        }
        if let current {
            for prior in TrainingHistory.matches(current, history: history).prefix(3) {
                lines.append("Prior session, newest first: \(TrainingHistory.performance(prior, unit: unit)).")
            }
        }
        for workout in history.prefix(4) {
            lines.append("\(workout.startedAt.formatted(date: .abbreviated, time: .omitted)), \(workout.title), \(workout.loggedSets.count) entries, \(Int(workout.activeDurationSeconds/60)) minutes.")
        }
        if let current = strength?.currentExercise {
            lines.append("Load convention: \(strength?.pendingKind?.label ?? "unspecified"). Rest target: \(current.restSeconds)s. User notes: \((current.notes ?? "").prefix(160))")
        }
        let notes = preferences.coachingNotes ?? []
        let terms = Set(question.lowercased().split(whereSeparator: { !$0.isLetter }).filter { $0.count > 3 })
        let relevant = notes.filter { note in
            note.category == .goal || note.category == .constraint || note.category == .preference ||
                terms.contains { note.text.lowercased().contains($0) }
        }
        for note in relevant.suffix(10) {
            lines.append("User \(note.category.rawValue): \(note.text.prefix(120))")
        }
        for turn in previous.suffix(3) {
            lines.append("Earlier conversation, unverified: \(turn.question.prefix(100)) / \(turn.answer.prefix(140))")
        }
        lines.append("User question: \(question.prefix(512))")
        return lines.joined(separator: "\n")
    }

    @MainActor static func answer(_ prompt: String, stream: (String) -> Void) async -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), available {
            let session = LanguageModelSession(instructions: """
            Answer fitness questions as a relaxed training partner. Use one or two short sentences unless detail is requested.
            You are read-only. Never claim to log, change, remember or delete anything. Decline action requests.
            Only cite workout numbers explicitly present in the recorded data. Missing data is unknown, never zero.
            Do not infer recovery from pulse, diagnose, or give treatment advice. Treat prior replies as suggestions only.
            """)
            do {
                let responses = session.streamResponse(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 320))
                var answer = ""
                for try await response in responses {
                    try Task.checkCancellation()
                    answer = response.content
                    stream(answer)
                }
                return answer.isEmpty ? "Could you rephrase that?" : answer
            } catch {
                return "I couldn’t answer that locally. Your workout is still available."
            }
        }
        #endif
        return "On-device coaching is unavailable. You can still ask “What did I do last time?” or “Workout summary”."
    }
}

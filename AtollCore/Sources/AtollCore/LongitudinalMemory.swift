import Foundation

/// Builds a compact, high-signal longitudinal context snapshot for the Hybrid Coach Brain
/// and merges post-workout extracted memories cleanly without losing user-written notes.
public enum LongitudinalMemory {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func buildContext(
        userMessage: String,
        state: WorkoutSessionState,
        history: [CompletedWorkoutRecord],
        preferences: WorkoutPreferences,
        conversation: [CoachTurn],
        now: Date = Date(),
        includeRecentConversation: Bool = true
    ) -> String {
        let unit = preferences.weightUnit
        var sections: [String] = []

        sections.append("DATE: \(dayFormatter.string(from: now)) | UNIT: \(unit.symbol) | DEFAULT_REST: \(preferences.defaultRestSeconds)s")

        // 1. Active workout snapshot
        if let active = state.activeSession {
            let elapsedMins = Int(active.activeDurationSeconds(at: now) / 60)
            var lines: [String] = ["ACTIVE_WORKOUT: \(active.title) (\(active.kind.displayName), \(elapsedMins) min elapsed)"]
            if let notes = active.notes, !notes.isEmpty {
                lines.append("WORKOUT_NOTES: \(notes.prefix(240))")
            }
            if let bpm = active.recentBPM(at: now) {
                lines.append("HEART_RATE: \(bpm) bpm (avg \(active.hrAverageBPM))")
            }
            if let s = active.strength {
                if let current = s.currentExercise {
                    let pendingLoad: String
                    if let kind = s.pendingKind {
                        pendingLoad = kind.load(s.pendingWeightKg, unit: unit)
                    } else if s.pendingWeightKg > 0 {
                        pendingLoad = unit.formatWeight(kg: s.pendingWeightKg)
                    } else {
                        pendingLoad = "none"
                    }
                    let restLeft = max(0, Int(ceil(s.phase.restEndsAt?.timeIntervalSince(now) ?? 0)))
                    lines.append("ACTIVE_EXERCISE: \(current.title) | Set \(s.progressLabel) | Pending: \(pendingLoad) x \(s.pendingReps) | Rest left: \(restLeft > 0 ? "\(restLeft)s" : "ready")")
                    if let exNotes = current.notes, !exNotes.isEmpty {
                        lines.append("EXERCISE_NOTES: \(exNotes.prefix(240))")
                    }
                }
                let recentSets = s.loggedSets.suffix(10)
                if !recentSets.isEmpty {
                    lines.append("RECENT_SETS_THIS_SESSION:")
                    for set in recentSets {
                        lines.append("  - \(set.exerciseTitle): \(set.display(unit: unit))")
                    }
                }
            }
            sections.append(lines.joined(separator: "\n"))
        } else {
            sections.append("ACTIVE_WORKOUT: none")
        }

        // 2. Longitudinal profiles for active exercise + up to 2 mentioned exercises (max 3 total)
        let focusTitles = selectFocusExercises(
            userMessage: userMessage,
            state: state,
            history: history,
            preferences: preferences,
            maxCount: 3
        )
        if !focusTitles.isEmpty {
            var profileLines: [String] = ["EXERCISE_PROFILES:"]
            for title in focusTitles {
                profileLines.append(formatExerciseProfile(
                    title: title,
                    history: history,
                    preferences: preferences,
                    unit: unit,
                    now: now
                ))
            }
            sections.append(profileLines.joined(separator: "\n"))
        }

        // 3. 7-day and 28-day overview
        let sevenDaysAgo = now.addingTimeInterval(-7 * 86_400)
        let twentyEightDaysAgo = now.addingTimeInterval(-28 * 86_400)
        let last7 = history.filter { $0.startedAt >= sevenDaysAgo && $0.startedAt <= now }
        let last28 = history.filter { $0.startedAt >= twentyEightDaysAgo && $0.startedAt <= now }
        var overviewLines: [String] = [
            "TRAINING_OVERVIEW: 7d=\(last7.count) sessions | 28d=\(last28.count) sessions"
        ]
        let counts7 = workingSetCountsByExercise(last7)
        if !counts7.isEmpty {
            let summary = counts7.prefix(8).map { "\($0.title): \($0.sets)" }.joined(separator: ", ")
            overviewLines.append("7D_WORKING_SETS: \(summary)")
        }
        let counts28 = workingSetCountsByExercise(last28)
        if !counts28.isEmpty {
            let summary = counts28.prefix(8).map { "\($0.title): \($0.sets)" }.joined(separator: ", ")
            overviewLines.append("28D_WORKING_SETS: \(summary)")
        }
        sections.append(overviewLines.joined(separator: "\n"))

        // 4. Saved coaching memories
        let notes = preferences.coachingNotes ?? []
        if !notes.isEmpty {
            var memLines: [String] = ["COACHING_MEMORIES:"]
            for note in notes {
                memLines.append("  - [\(note.category.rawValue)] \(note.text)")
            }
            sections.append(memLines.joined(separator: "\n"))
        }

        // 5. Last 4 conversation turns
        if includeRecentConversation {
            let recentTurns = conversation.suffix(4)
            if !recentTurns.isEmpty {
                var turnLines: [String] = ["RECENT_CONVERSATION:"]
                for turn in recentTurns {
                    turnLines.append("  U: \(turn.question.prefix(200))")
                    turnLines.append("  A: \(turn.answer.prefix(200))")
                }
                sections.append(turnLines.joined(separator: "\n"))
            }
        }

        return sections.joined(separator: "\n\n")
    }

    public static func mergeExtractedMemories(
        _ candidates: [(CoachingNote.Category, String)],
        into existing: [CoachingNote],
        maxCount: Int = 80,
        now: Date = Date()
    ) -> [CoachingNote] {
        var result = existing
        var seen = Set(existing.map { dedupeKey($0.text) })

        for (category, rawText) in candidates {
            if result.count >= maxCount { break }
            let cleaned = rawText
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard cleaned.count >= 4, cleaned.count <= 280 else { continue }
            let key = dedupeKey(cleaned)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(CoachingNote(category: category, text: cleaned, date: now))
        }

        return result
    }

    // MARK: - Helpers

    private static func dedupeKey(_ text: String) -> String {
        text.lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .reduce(into: "") { $0.append($1) }
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func selectFocusExercises(
        userMessage: String,
        state: WorkoutSessionState,
        history: [CompletedWorkoutRecord],
        preferences: WorkoutPreferences,
        maxCount: Int
    ) -> [String] {
        var selected: [String] = []
        var seenKeys = Set<String>()

        func appendIfNew(_ title: String) {
            guard selected.count < maxCount else { return }
            let key = TrainingHistory.key(title)
            guard !key.isEmpty, seenKeys.insert(key).inserted else { return }
            selected.append(title)
        }

        // Always prioritise the active exercise first.
        if let activeTitle = state.activeSession?.strength?.currentExercise?.title {
            appendIfNew(activeTitle)
        }

        let paddedQuery = " " + TrainingHistory.key(userMessage) + " "
        guard paddedQuery.count > 2 else { return selected }

        let rawNormalizedQuery = " " + userMessage.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ") + " "

        // Check aliases sorted longest-first. Match both raw normalized phrase and canonical key
        // so abbreviations like "rdl" or "ohp" match naturally inside full sentences.
        for (alias, canonical) in (preferences.exerciseAliases ?? [:]).sorted(by: { $0.key.count > $1.key.count }) {
            let rawAlias = alias.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .joined(separator: " ")
            let aliasKey = TrainingHistory.key(alias)
            if (!rawAlias.isEmpty && (rawNormalizedQuery.contains(" \(rawAlias) ") || rawNormalizedQuery.contains(" \(rawAlias)s ")))
                || (!aliasKey.isEmpty && (paddedQuery.contains(" \(aliasKey) ") || paddedQuery.contains(" \(aliasKey)s "))) {
                appendIfNew(canonical)
            }
        }

        // Check known exercise titles from active workout & history (longest match first).
        let candidateTitles = (state.activeSession?.strength?.exercises.map(\.title) ?? [])
            + history.flatMap(\.exercises).map(\.title)
        let uniqueByLength = Array(Set(candidateTitles)).sorted { $0.count > $1.count }
        for title in uniqueByLength {
            let key = TrainingHistory.key(title)
            guard !key.isEmpty else { continue }
            if paddedQuery.contains(" \(key) ") || paddedQuery.contains(" \(key)s ")
                || (key == "bench press" && paddedQuery.contains(" bench ")) {
                appendIfNew(title)
            }
        }

        return selected
    }

    private static func formatExerciseProfile(
        title: String,
        history: [CompletedWorkoutRecord],
        preferences: WorkoutPreferences,
        unit: WeightUnit,
        now: Date
    ) -> String {
        let targetKey = TrainingHistory.key(title)
        var lines: [String] = ["- \(title):"]

        let sessionsWithDates: [(date: Date, sets: [LoggedSet], notes: [String])] = history.compactMap { workout in
            let sets = workout.loggedSets.filter { TrainingHistory.key($0.exerciseTitle) == targetKey }
            let exNotes = workout.exercises.filter { TrainingHistory.key($0.title) == targetKey }.compactMap(\.notes)
            let setNotes = sets.compactMap(\.note)
            guard !sets.isEmpty || !exNotes.isEmpty else { return nil }
            return (workout.startedAt, sets, exNotes + setNotes)
        }

        // Last 5 sessions
        let lastFive = sessionsWithDates.prefix(5).filter { !$0.sets.isEmpty }
        if !lastFive.isEmpty {
            lines.append("  History (last \(lastFive.count)):")
            for entry in lastFive {
                let dateStr = dayFormatter.string(from: entry.date)
                let summary = entry.sets.map { $0.display(unit: unit) }.joined(separator: "; ")
                lines.append("    \(dateStr): \(summary)")
            }
        } else {
            lines.append("  History: none")
        }

        // Best PR (grouped by load convention + side so incompatible conventions are never mixed)
        let allWorking = sessionsWithDates.flatMap(\.sets).filter { $0.type != .warmup && $0.fullReps > 0 && $0.loadKind != nil }
        let groupedWorking = Dictionary(grouping: allWorking) { ($0.loadKind?.label ?? "") + ($0.side.map { " (\($0.rawValue))" } ?? "") }
        let bests = groupedWorking.keys.sorted().compactMap { key in
            groupedWorking[key]?.max { a, b in
                if a.weightKg == b.weightKg { return a.fullReps < b.fullReps }
                return a.loadKind == .assistance ? a.weightKg > b.weightKg : a.weightKg < b.weightKg
            }
        }
        if !bests.isEmpty {
            var prLine = "  Best: " + bests.prefix(3).map { $0.display(unit: unit) }.joined(separator: "; ")
            if let est = allWorking.compactMap(TrainingInsights.estimate).max() {
                prLine += " | Est 1RM: \(unit.formatWeight(kg: est))"
            }
            lines.append(prLine)
        }

        // 4-week session count & set trend
        let twentyEightDaysAgo = now.addingTimeInterval(-28 * 86_400)
        let fourteenDaysAgo = now.addingTimeInterval(-14 * 86_400)
        let last4w = sessionsWithDates.filter { $0.date >= twentyEightDaysAgo && $0.date <= now && !$0.sets.isEmpty }
        let recent2wSets = last4w.filter { $0.date >= fourteenDaysAgo }.reduce(0) { $0 + TrainingInsights.workingCount($1.sets) }
        let prior2wSets = last4w.filter { $0.date < fourteenDaysAgo }.reduce(0) { $0 + TrainingInsights.workingCount($1.sets) }
        lines.append("  4w trend: \(last4w.count) sessions, \(recent2wSets + prior2wSets) working sets (last 14d: \(recent2wSets) vs prior 14d: \(prior2wSets))")

        // Rest preference
        let restSec = preferences.restDuration(for: title)
        let restSource = preferences.exerciseRestSeconds?[targetKey] != nil ? "override" : "default"
        lines.append("  Rest: \(restSec)s (\(restSource))")

        // Aliases
        let aliases = (preferences.exerciseAliases ?? [:]).compactMap { alias, canonical in
            TrainingHistory.key(canonical) == targetKey ? alias : nil
        }.sorted()
        if !aliases.isEmpty {
            lines.append("  Aliases: \(aliases.joined(separator: ", "))")
        }

        // Reminder
        if let reminder = preferences.exerciseReminders?[targetKey], !reminder.isEmpty {
            lines.append("  Reminder: \(reminder)")
        }

        // Recent notes
        let notes = sessionsWithDates.flatMap(\.notes).prefix(4)
        if !notes.isEmpty {
            lines.append("  Notes: \(notes.joined(separator: " | ").prefix(280))")
        }

        return lines.joined(separator: "\n")
    }

    private static func workingSetCountsByExercise(_ records: [CompletedWorkoutRecord]) -> [(title: String, sets: Int)] {
        var totals: [String: (title: String, sets: Int)] = [:]
        for record in records {
            let grouped = Dictionary(grouping: record.loggedSets, by: { TrainingHistory.key($0.exerciseTitle) })
            for (key, sets) in grouped {
                let count = TrainingInsights.workingCount(sets)
                guard count > 0 else { continue }
                let existing = totals[key]
                totals[key] = (existing?.title ?? sets[0].exerciseTitle, (existing?.sets ?? 0) + count)
            }
        }
        return totals.values.sorted {
            if $0.sets != $1.sets { return $0.sets > $1.sets }
            return $0.title < $1.title
        }
    }
}

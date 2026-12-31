import Foundation

/// Local, read-only answers. Group names are deliberately narrow estimates from
/// exercise labels. A linked drop, side or rest-pause is still one working set.
public struct TrainingInsights {
    public let state: WorkoutSessionState
    public let history: [CompletedWorkoutRecord]
    public let preferences: WorkoutPreferences
    public let now: Date
    private var unit: WeightUnit { preferences.weightUnit }
    private var current: StrengthSessionData? { state.activeSession?.strength }
    private var recent: [CompletedWorkoutRecord] {
        history.filter { (0..<604800).contains(now.timeIntervalSince($0.startedAt)) }
    }

    public init(state: WorkoutSessionState, history: [CompletedWorkoutRecord], preferences: WorkoutPreferences, now: Date = .now) {
        self.state = state
        self.history = history
        self.preferences = preferences
        self.now = now
    }

    public static func workingCount(_ sets: [LoggedSet]) -> Int {
        var grouped: Set<UUID> = []
        return sets.filter { set in
            guard set.type != .warmup else { return false }
            if let id = set.groupID, [.unilateral, .drop, .restPause].contains(set.method) {
                return grouped.insert(id).inserted
            }
            return true
        }.count
    }

    public static func estimate(_ set: LoggedSet) -> Double? {
        guard set.type != .warmup, set.loadKind == .total, set.side == nil,
              set.fullReps == set.reps, (1...10).contains(set.reps), set.weightKg > 0,
              set.method == nil else { return nil }
        return set.reps == 1 ? set.weightKg : set.weightKg * (1 + Double(set.reps) / 30)
    }

    // No provider in this build can make a metered request. A positive limit
    // never authorises data sharing, payment or a background connection.
    public var budgetSummary: String {
        let limit = max(0, preferences.monthlyLimitGBP ?? 0)
        return limit == 0
            ? "Paid AI is blocked by your £0 limit. Voice, logging and analysis run locally."
            : "£0 spent of £\(limit) this month. Only on-device providers are enabled."
    }

    private let groups: [(String, [String])] = [
        ("back", ["row", "pulldown", "pullup", "chin up", "chinup", "pull down", "pullover"]),
        ("shoulder", ["shoulder", "overhead press", "lateral raise", "rear delt", "front raise", "military press"]),
        ("chest", ["bench press", "chest press", "chest fly", "push up", "pushup", "incline press", "pec deck"]),
        ("leg", ["leg press", "leg curl", "leg extension", "lunge", "squat", "deadlift", "calf raise", "hip thrust"]),
        ("bicep", ["bicep", "hammer curl", "cable curl", "barbell curl", "dumbbell curl"]),
        ("tricep", ["tricep", "pushdown", "skull crusher"])
    ]

    private func exercise(_ q: String) -> String? {
        let names = history.flatMap(\.exercises).map(\.title) + (current?.exercises.map(\.title) ?? [])
        let padded = " " + q + " "
        let matches = names.filter { title in
            let name = TrainingHistory.key(title)
            return padded.contains(" \(name) ") || padded.contains(" \(name)s ") ||
                (name == "bench press" && padded.contains(" bench "))
        }
        if let explicit = matches.max(by: { $0.count < $1.count }) { return explicit }
        for (alias, name) in (preferences.exerciseAliases ?? [:]).sorted(by: { $0.key.count > $1.key.count }) {
            if padded.contains(" \(alias) ") { return name }
        }
        if q.contains(" on ") && !q.contains("this exercise") && !q.contains(" on it") { return nil }
        return current?.currentExercise?.title
    }

    public func answer(_ question: String) -> String? {
        let q = TrainingHistory.key(question)
        func asks(_ words: String...) -> Bool { words.contains(where: q.contains) }
        if asks("budget", "ai spend", "how much have i spent", "inference cost") { return budgetSummary }
        if asks("what did we decide", "what did we agree", "our decisions", "what have we agreed") {
            let calendar = Calendar.current
            let previousMonth = calendar.date(byAdding: .month, value: -1, to: now) ?? now
            let notes = (preferences.coachingNotes ?? []).filter {
                $0.category == .decision && (!q.contains("last month") || calendar.isDate($0.date, equalTo: previousMonth, toGranularity: .month))
            }
            return notes.isEmpty ? "I don’t have a decision saved for that period." :
                notes.suffix(3).map { String($0.text.prefix(180)) }.joined(separator: ". ")
        }
        if asks("last workout", "last session", "last time"), asks("heart rate", "pulse", "bpm") {
            guard let last = history.first, last.averageBPM > 0 else { return "No heart rate data for the last workout." }
            return "Last workout, \(last.averageBPM) beats per minute on average. Peak \(last.maxBPM)."
        }
        if asks("compare", "compared to"), asks("last week", "previous week") {
            guard let active = state.activeSession else { return "Start a workout to compare it with last week." }
            let calendar = Calendar.current
            guard let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
                  let window = calendar.dateInterval(of: .weekOfYear, for: lastWeek),
                  let previous = history.first(where: { window.contains($0.startedAt) && $0.kind == active.kind }) else {
                return "No \(active.kind.displayName.lowercased()) workout recorded last week."
            }
            let count = Self.workingCount(current?.loggedSets ?? [])
            let oldCount = Self.workingCount(previous.loggedSets)
            let comparison = active.kind == .strength ? "\(count) working sets so far versus \(oldCount) in \(previous.title) last week. " : ""
            return comparison + "\(Int(active.activeDurationSeconds(at: now) / 60)) minutes so far versus \(Int(previous.activeDurationSeconds / 60)) then."
        }
        if asks("how often", "frequency", "how many workouts", "how many times have i trained") {
            let days = Set(recent.map { Calendar.current.startOfDay(for: $0.startedAt) })
            return "\(recent.count) completed workouts across \(days.count) days in the last seven days."
        }
        if asks("how much", "neglect", "how many", "volume", "workload", "how often"),
           let group = groups.first(where: { q.contains($0.0) }) {
            let sets = (recent.flatMap(\.loggedSets) + (current?.loggedSets ?? [])).filter { set in
                let name = " " + TrainingHistory.key(set.exerciseTitle) + " "
                return group.1.contains { name.contains(" \($0) ") || name.contains(" \($0)s ") }
            }
            let count = Self.workingCount(sets)
            let names = Set(sets.filter { $0.type != .warmup }.map(\.exerciseTitle)).sorted().prefix(4)
            let list = names.isEmpty ? "" : " Matches include \(names.joined(separator: ", "))."
            return "I found \(count) likely \(group.0) working sets in seven days, based on exercise names." + list
                + (asks("neglect") ? " That alone can’t establish neglect." : "")
        }
        if asks("volume", "how much weight have i lifted", "tonnage") {
            let useActive = state.isActive && !asks("week", "recent")
            let sets = useActive ? current?.loggedSets ?? [] : recent.flatMap(\.loggedSets)
            let scope = useActive ? "this workout" : "in completed workouts over seven days"
            let volume = sets.reduce(0.0) { $0 + $1.volumeKg }
            guard volume > 0 else { return "No total-load working reps \(scope). Set the load to Total to track volume." }
            return "\(unit.formatWeight(kg: volume)) of volume \(scope), counting only total loads and full working reps."
        }
        if asks("one rep max", "one repetition max", "1rm", "1 rm", "personal record", "my best", "my pr", "heaviest", "progress", "last time", "last lift", "stall") {
            guard let name = exercise(q) else {
                if asks("last time"), let last = history.first {
                    return "Last workout was \(last.title). \(Self.workingCount(last.loggedSets)) working sets in \(Int(last.activeDurationSeconds / 60)) minutes."
                }
                return "Which exercise? Include its name, like “What’s my best bench press?”"
            }
            let matches = TrainingHistory.matches(name, history: history)
            if asks("last time", "last lift") {
                guard let last = matches.first else { return "No previous sets for \(name)." }
                return "\(name) last time, \(TrainingHistory.performance(last, unit: unit))."
            }
            let active = (current?.loggedSets ?? []).filter { TrainingHistory.key($0.exerciseTitle) == TrainingHistory.key(name) }
            let all = (active + matches.flatMap { $0 }).filter { $0.type != .warmup }
            if asks("one rep max", "one repetition max", "1rm", "1 rm") {
                guard let best = all.compactMap(Self.estimate).max() else {
                    return "For \(name) I need a total load and one to ten full, unassisted reps in a straight set."
                }
                return "\(name), about \(unit.formatWeight(kg: best)). Epley estimate from total-load sets of up to ten reps. Effort and technique affect it."
            }
            if asks("progress", "stall") {
                let sessions = (active.isEmpty ? [] : [active]) + matches
                guard sessions.count >= 2 else { return "I need two sessions of \(name) to compare." }
                let latest = TrainingHistory.performance(sessions[0], unit: unit)
                let older = TrainingHistory.performance(sessions[1], unit: unit)
                return "\(name), \(latest) most recently. Before that, \(older)." + (asks("stall") ? " Two sessions can’t explain a stall. Compare rest, range of motion and effort before changing the load." : "")
            }
            let eligible = all.filter { $0.fullReps > 0 && $0.loadKind != nil }
            let groups = Dictionary(grouping: eligible) { ($0.loadKind?.label ?? "") + ($0.side?.rawValue ?? "") }
            guard !groups.isEmpty else { return "No comparable full reps with a specified load convention for \(name)." }
            let bests = groups.keys.sorted().compactMap { key in
                groups[key]?.max { a, b in
                    if a.weightKg == b.weightKg { return a.fullReps < b.fullReps }
                    return a.loadKind == .assistance ? a.weightKg > b.weightKg : a.weightKg < b.weightKg
                }
            }
            return "\(name) bests by load, " + bests.prefix(4).map { $0.display(unit: unit) }.joined(separator: ". ") + "."
        }
        return nil
    }

    /// Only used when the user wants coaching and the on-device model is unavailable.
    public func suggestion(for question: String) -> String? {
        let q = TrainingHistory.key(question)
        guard ["start with", "train today", "suggest a workout", "workout idea", "what should i do", "plan a workout"].contains(where: q.contains) else { return nil }
        let notes = preferences.coachingNotes ?? []
        let goals = notes.filter { $0.category == .goal || $0.category == .preference }.suffix(3)
        let terms = goals.flatMap { TrainingHistory.key($0.text).split(separator: " ").filter { $0.count > 3 }.map(String.init) }
        let counts = Dictionary(grouping: recent.flatMap(\.loggedSets).filter { $0.type != .warmup }, by: { TrainingHistory.key($0.exerciseTitle) })
        let names = Set(history.prefix(12).flatMap(\.exercises).map(\.title))
        if notes.contains(where: { $0.category == .constraint }) {
            return "You’ve saved training constraints. Check those first. I can show recent work by exercise to help you choose."
        }
        let ranked = names.sorted { lhs, rhs in
            func score(_ name: String) -> Int {
                let key = TrainingHistory.key(name)
                let priority = terms.contains { key.contains(String($0.dropLast($0.hasSuffix("s") ? 1 : 0))) }
                return (priority ? -1000 : 0) + Self.workingCount(counts[key] ?? [])
            }
            if score(lhs) == score(rhs) { return lhs < rhs }
            return score(lhs) < score(rhs)
        }
        guard let first = ranked.first else { return "What’s your main goal and which exercises do you like? I don’t have any workout history yet." }
        return "Consider starting with \(first). I prioritised your saved preferences and exercises with less recorded work this week." +
            (ranked.count > 1 && q.contains("workout") ? " Other options include \(ranked.dropFirst().prefix(2).joined(separator: " and "))." : "")
    }
}

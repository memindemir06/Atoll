import Foundation

public struct CoachingNote: Codable, Hashable, Identifiable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        case goal, constraint, preference, decision
    }
    public var id = UUID()
    public var category: Category
    public var text: String
    public var date = Date()
}

extension LoadKind {
    public var label: String {
        switch self {
        case .total: return "Total"
        case .perDumbbell: return "Per dumbbell"
        case .perSide: return "Per side"
        case .added: return "Added"
        case .assistance: return "Assistance"
        case .stack: return "Stack"
        case .bodyweight: return "Bodyweight"
        }
    }

    func load(_ kg: Double, unit: WeightUnit) -> String {
        if self == .bodyweight { return "Bodyweight" }
        if self == .stack { return "Stack \(kg.formatted())" }
        let weight = unit.formatWeight(kg: kg)
        return self == .total ? weight : "\(weight) \(label.lowercased())"
    }
}

public struct CoachError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

extension LoggedSet {
    /// Aggregate only known total external loads. Never add assistance, machine
    /// markings, per-side or unknown loads to a total-weight volume chart.
    public var volumeKg: Double {
        loadKind == .total && type != .warmup ? weightKg * Double(fullReps) : 0
    }

    public func display(unit: WeightUnit) -> String {
        var parts: [String] = []
        if let side { parts.append(side.rawValue.capitalized) }
        if weightKg > 0 || loadKind == .bodyweight {
            parts.append(loadKind?.load(weightKg, unit: unit) ?? unit.formatWeight(kg: weightKg))
        }
        if reps > 0 {
            parts.append(parts.isEmpty ? "\(reps) reps" : "× \(reps)")
        }
        if let seconds { parts.append("\(seconds) s") }
        if let metres { parts.append("\(metres.formatted()) m") }
        if let partials, partials > 0 { parts.append("· \(partials) partial") }
        if let assisted, assisted > 0 { parts.append("· \(assisted) assisted") }
        if type != .normal { parts.append("· \(type.rawValue)") }
        if let rir { parts.append("· \(rir) RIR") }
        if let rpe { parts.append("· RPE \(rpe.formatted())") }
        return parts.joined(separator: " ")
    }

    func validate() throws {
        guard (0...2000).contains(weightKg), (0...1000).contains(reps),
              reps > 0 || seconds != nil || metres != nil else {
            throw CoachError("Check the load and give me reps, time or distance.")
        }
        guard (0...reps).contains(partials ?? 0), (0...(reps - (partials ?? 0))).contains(assisted ?? 0) else {
            throw CoachError("How many total reps, including partials and assisted reps?")
        }
        guard (0...10).contains(rpe ?? 0), (0...100).contains(rir ?? 0),
              (1...86400).contains(seconds ?? 1), (0.01...1_000_000).contains(metres ?? 1),
              (note?.count ?? 0) <= 1000 else {
            throw CoachError("Check the effort, duration, distance or note.")
        }
        if loadKind == .bodyweight && weightKg != 0 { throw CoachError("Was that added weight or assistance?") }
        if weightKg == 0 && [.perSide, .perDumbbell, .assistance, .added, .stack].contains(loadKind) {
            throw CoachError("What weight did you use?")
        }
    }
}

extension StrengthSessionData {
    public var progressLabel: String {
        guard currentExercise != nil else { return "—" }
        return totalPlannedSetsInCurrentExercise > 0
            ? "\(currentSetDisplayNumber)/\(totalPlannedSetsInCurrentExercise)" : "\(currentSetDisplayNumber)"
    }

    mutating func applyRestPreferences(_ preferences: WorkoutPreferences) {
        defaultRestSeconds = preferences.defaultRestSeconds
        for i in exercises.indices where exercises[i].sets.isEmpty {
            exercises[i].restSeconds = exercises[i].restOverrideSeconds ?? preferences.restDuration(for: exercises[i].title)
        }
    }

    var lastHere: LoggedSet? { loggedSets.last { $0.exerciseIndex == currentExerciseIndex } }

    mutating func refreshTargets(from historical: LoggedSet? = nil) {
        let set = lastHere ?? historical
        currentSetIndex = loggedSets.filter { $0.exerciseIndex == currentExerciseIndex }.count
        pendingWeightKg = set?.weightKg ?? 0
        pendingReps = set?.reps ?? 0
        pendingKind = set?.loadKind ?? currentExercise?.loadKind
        hasPendingLoad = set != nil && (set?.reps ?? 0) > 0
        skipNextRest = nil
    }
}

extension WorkoutPreferences {
    /// Use an explicit exercise rule before the user's compound or general default.
    /// The compound rule applies to these conventional lifts, never inferred from kg.
    func restDuration(for title: String) -> Int {
        let key = TrainingHistory.key(title)
        if let seconds = exerciseRestSeconds?[key] { return seconds }
        let commonCompounds = ["bench press", "squat", "back squat", "front squat", "barbell squat",
                               "deadlift", "sumo deadlift", "romanian deadlift", "trap bar deadlift",
                               "overhead press", "barbell row", "military press", "leg press"]
        if let seconds = heavyCompoundRestSeconds, commonCompounds.contains(key) { return seconds }
        return defaultRestSeconds
    }
}

public enum TrainingHistory {
    public static func key(_ title: String) -> String {
        let words = title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0 == "db" ? "dumbbell" : String($0) }.joined(separator: " ")
        switch words {
        case "pull downs", "pulldown", "pulldowns", "lat pull downs", "lat pull down", "lat pulldowns": return "lat pulldown"
        case "pull ups", "pull up", "pullups": return "pullup"
        case "bench", "barbell bench press", "bench press barbell": return "bench press"
        case "dumbbell presses": return "dumbbell press"
        case "squats": return "squat"
        case "deadlifts": return "deadlift"
        case "rdl", "rdls": return "romanian deadlift"
        case "ohp": return "overhead press"
        case "chin ups", "chin up", "chinups": return "chinup"
        case "push ups", "push up", "pushups": return "pushup"
        default:
            for ending in [" rows", " curls", " raises", " squats", " extensions", " lunges", " deadlifts"] where words.hasSuffix(ending) {
                return String(words.dropLast())
            }
            return words
        }
    }

    public static func matches(_ title: String, history: [CompletedWorkoutRecord]) -> [[LoggedSet]] {
        let target = key(title)
        return history.compactMap { workout in
            let matches = workout.loggedSets.filter { key($0.exerciseTitle) == target }
            return matches.isEmpty ? nil : matches
        }
    }

    static func reference(_ sets: [LoggedSet]) -> LoggedSet? {
        // A warm-up or trailing drop is seldom the intended load for "same weight".
        sets.first { $0.type == .normal || $0.type == .failure } ?? sets.first
    }

    static func isRepRecord(_ set: LoggedSet, earlier: [LoggedSet]) -> Bool {
        guard set.type != .warmup, set.fullReps > 0, set.method == nil,
              set.seconds == nil, set.metres == nil, set.loadKind != nil else { return false }
        let previous = earlier.filter {
            $0.type != .warmup && $0.fullReps > 0 && $0.method == nil &&
            $0.seconds == nil && $0.metres == nil && $0.loadKind == set.loadKind &&
            $0.weightKg == set.weightKg && $0.side == set.side && key($0.exerciseTitle) == key(set.exerciseTitle)
        }
        guard let best = previous.map(\.fullReps).max() else { return false }
        return set.fullReps > best
    }

    public static func performance(_ sets: [LoggedSet], unit: WeightUnit) -> String {
        guard let first = sets.first else { return "No previous sets." }
        if sets.allSatisfy({ $0.weightKg == first.weightKg && $0.loadKind == first.loadKind &&
            $0.type == .normal && $0.fullReps == $0.reps && $0.reps > 0 && $0.side == nil &&
            $0.seconds == nil && $0.metres == nil }) {
            let weight = first.loadKind?.load(first.weightKg, unit: unit) ?? unit.formatWeight(kg: first.weightKg)
            return "\(weight) for " + sets.prefix(6).map { String($0.reps) }.joined(separator: ", ")
        }
        return sets.prefix(4).map { $0.display(unit: unit) }.joined(separator: ", ")
    }

    public static func edited(_ source: CompletedWorkoutRecord) throws -> CompletedWorkoutRecord {
        var record = source
        record.title = try name(record.title)
        guard record.endedAt >= record.startedAt else { throw CoachError("Check the finish time.") }
        for i in record.exercises.indices {
            let oldName = record.exercises[i].title
            let newName = try name(oldName)
            record.exercises[i].title = newName
            if record.exercises[i].exerciseTemplateID.hasPrefix("local:") {
                record.exercises[i].exerciseTemplateID = "local:" + key(newName)
            }
        }
        var counts: [Int: Int] = [:]
        for i in record.loggedSets.indices {
            let index = record.loggedSets[i].exerciseIndex
            guard record.exercises.indices.contains(index) else { throw CoachError("Choose an exercise for each set.") }
            record.loggedSets[i].setIndex = counts[index, default: 0]
            counts[index, default: 0] += 1
            record.loggedSets[i].exerciseTitle = record.exercises[index].title
            record.loggedSets[i].exerciseTemplateID = record.exercises[index].exerciseTemplateID
            try record.loggedSets[i].validate()
        }
        try reconcileGroups(&record.loggedSets)
        record.totalVolumeKg = record.loggedSets.reduce(0) { $0 + $1.volumeKg }
        return record
    }

    /// Manual deletions must not strand one half of a pair or a lone drop.
    static func reconcileGroups(_ sets: inout [LoggedSet]) throws {
        guard Set(sets.map(\.id)).count == sets.count else { throw CoachError("Duplicate set. Reopen the workout.") }
        let groups = Dictionary(grouping: sets.indices.filter { sets[$0].groupID != nil }) { sets[$0].groupID }
        for indices in groups.values {
            guard let first = indices.first else { continue }
            if indices.count == 1 {
                sets[first].method = nil
                sets[first].groupID = nil
                if sets[first].type == .dropset { sets[first].type = .normal }
                continue
            }
            let original = sets[first]
            guard indices.allSatisfy({ sets[$0].method == original.method && sets[$0].exerciseIndex == original.exerciseIndex }) else {
                throw CoachError("Keep linked sets together on the same exercise.")
            }
            switch original.method {
            case .unilateral:
                guard indices.count == 2, Set(indices.compactMap { sets[$0].side }) == [.left, .right] else {
                    throw CoachError("The pair needs a left and a right side.")
                }
            case .drop:
                if sets[first].type == .dropset { sets[first].type = .normal }
                var preceding = original
                for i in indices.dropFirst() {
                    guard sets[i].loadKind == preceding.loadKind, sets[i].weightKg < preceding.weightKg else {
                        throw CoachError("Each drop needs a lower weight using the same convention.")
                    }
                    preceding = sets[i]
                }
            case .restPause: break
            default: throw CoachError("Check the linked set type.")
            }
        }
    }

    static func name(_ text: String) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(clean.count), clean.contains(where: \.isLetter) else {
            throw CoachError("What’s the name?")
        }
        return clean
    }
}

public struct CoachTurn: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let sessionID: UUID?
    public let question: String
    public let answer: String
    public let advisory: Bool
    public var date = Date()
    public var sttMs: Int? = nil
    public var llmMs: Int? = nil
    public var ttsMs: Int? = nil
    public var route: String? = nil
}

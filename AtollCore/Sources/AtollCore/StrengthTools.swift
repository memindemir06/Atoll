import Foundation

enum StrengthTools {
    static func effects(_ session: ActiveWorkoutSession) -> [WorkoutSideEffect] {
        var result: [WorkoutSideEffect] = [.cancelRestExpiry, .persistActiveSession(session), .updateLiveActivity(force: true)]
        if let deadline = session.strength?.phase.restEndsAt {
            result.append(.scheduleRestExpiry(endsAt: deadline))
        }
        return result
    }

    static func select(_ name: String, in s: inout StrengthSessionData,
                       preferences: WorkoutPreferences, history: [CompletedWorkoutRecord], rename: Bool = false) throws -> String {
        let clean = try TrainingHistory.name(name)
        let resolved = preferences.exerciseAliases?[TrainingHistory.key(clean)] ?? clean
        let key = TrainingHistory.key(resolved)
        guard !["cable machine", "machine", "the cable machine", "rows", "row", "press", "cables", "dumbbells",
                "leg day", "legs day", "chest day", "back day", "push day", "pull day",
                "arm day", "arms day", "shoulder day", "shoulders day",
                "upper body", "lower body", "full body"].contains(key) else {
            throw CoachError("Which exercise do you mean?")
        }
        let priorSets = TrainingHistory.matches(resolved, history: history).first ?? []
        let previous = TrainingHistory.reference(priorSets)
        let existing = s.exercises.firstIndex { TrainingHistory.key($0.title) == key }
        let title = previous?.exerciseTitle ?? (key == "lat pulldown" ? "Lat Pulldown" : resolved.capitalized)
        let template = "local:" + key
        if rename {
            let index = s.currentExerciseIndex
            guard s.currentExercise != nil, existing == nil || existing == index else {
                throw CoachError("Which exercise should I change?")
            }
            s.exercises[index].title = title
            s.exercises[index].exerciseTemplateID = template
            s.exercises[index].restSeconds = preferences.restDuration(for: title)
            s.exercises[index].loadKind = s.lastHere?.loadKind ?? previous?.loadKind
            for i in s.loggedSets.indices where s.loggedSets[i].exerciseIndex == index {
                s.loggedSets[i].exerciseTitle = title
                s.loggedSets[i].exerciseTemplateID = template
            }
        } else if let existing {
            s.currentExerciseIndex = existing
        } else {
            var exercise = StrengthExercisePlan(exerciseTemplateID: template, title: title,
                                                restSeconds: preferences.restDuration(for: title), sets: [])
            exercise.loadKind = previous?.loadKind
            s.currentExerciseIndex = s.exercises.count
            s.exercises.append(exercise)
        }
        if !rename {
            if s.phase.isResting && !s.loggedSets.isEmpty { s.loggedSets[s.loggedSets.count - 1].restUntil = nil }
            s.phase = .ready
        }
        s.refreshTargets(from: previous)
        let label = s.currentExercise?.title ?? title
        guard !priorSets.isEmpty, preferences.quietMode != true else { return "\(label)." }
        return "\(label). Last time, " + TrainingHistory.performance(priorSets, unit: preferences.weightUnit) + "."
    }

    static func log(_ inputs: [SetInput], method: SetMethod?, in s: inout StrengthSessionData,
                    bpm: Int, now: Date) throws -> [LoggedSet] {
        guard let exercise = s.currentExercise else { throw CoachError("Which exercise first?") }
        guard (1...12).contains(inputs.count), method != nil || inputs.count == 1 else {
            throw CoachError("How many sets did you do?")
        }
        if method == .unilateral {
            guard inputs.count == 2, Set(inputs.compactMap(\.side)) == [.left, .right] else {
                throw CoachError("How many on the left and right?")
            }
        }
        if method == .superset || method == .giant {
            throw CoachError("Link those exercises first.")
        }
        let continuation = method == .drop || method == .restPause
        var groupID: UUID? = method == nil ? nil : UUID()
        if continuation && inputs.count == 1 {
            guard var last = s.loggedSets.last, last.exerciseIndex == s.currentExerciseIndex,
                  last.method == nil || last.method == method else { throw CoachError("Which set should I link that to?") }
            groupID = last.groupID ?? groupID
            last.groupID = groupID
            last.method = method
            last.restUntil = nil
            s.loggedSets[s.loggedSets.count - 1] = last
        }
        let start = s.loggedSets.count
        // Resolve each side against its own previous weight, before either side is appended.
        let lastPair = s.lastHere.flatMap { $0.method == .unilateral && s.pendingReps > 0 ? $0.groupID : nil }
        let previousSides = lastPair.map { id in s.loggedSets.filter { $0.groupID == id } } ?? []
        for (i, input) in inputs.enumerated() {
            let old = s.lastHere
            if !previousSides.isEmpty && input.side == nil && input.weightKg == nil && method != .unilateral {
                throw CoachError("How many on the left and right?")
            }
            let previousSide = previousSides.first { $0.side == input.side }
            var reps = input.reps
            var seconds = input.seconds
            var metres = input.metres
            if input.repeatLast {
                guard old?.method == nil, s.pendingReps > 0 || old?.seconds != nil || old?.metres != nil else {
                    throw CoachError("What weight and reps?")
                }
                reps = reps ?? s.pendingReps
                seconds = seconds ?? old?.seconds
                metres = metres ?? old?.metres
            } else if let more = input.moreReps {
                guard let base = old?.reps ?? (s.pendingReps > 0 ? s.pendingReps : nil), (-100...100).contains(more) else {
                    throw CoachError("How many reps?")
                }
                reps = base + more
            }
            let timed = seconds != nil || metres != nil
            let inherit = s.hasPendingLoad == true || (s.hasPendingLoad == nil && old != nil)
            let previousKind = previousSide?.loadKind ?? s.pendingKind ?? exercise.loadKind
            let previousWeight = previousSide?.weightKg ?? s.pendingWeightKg
            let kind = input.kind ?? (timed && !input.repeatLast ? nil : previousKind)
            let weight = input.weightKg ?? (kind == .bodyweight ? 0 : (!timed && inherit) || input.repeatLast ? previousWeight : nil)
            guard weight != nil || timed else { throw CoachError("What weight and reps, or was that bodyweight?") }
            guard let reps = reps ?? (timed ? 0 : nil) else { throw CoachError("How many reps?") }
            let isDrop = method == .drop && (inputs.count == 1 || i > 0)
            if isDrop && (input.weightKg == nil || (weight ?? 0) >= (old?.weightKg ?? 0) || kind != old?.loadKind) {
                throw CoachError("What was the lower weight and rep count?")
            }
            guard (weight ?? 0) >= 0, reps >= 0 else { throw CoachError("Check the weight and reps.") }
            var set = LoggedSet(exerciseIndex: s.currentExerciseIndex, exerciseTemplateID: exercise.exerciseTemplateID,
                                exerciseTitle: exercise.title, setIndex: s.currentSetIndex, type: input.type ?? (isDrop ? .dropset : .normal),
                                weightKg: weight ?? 0, reps: reps, completedAt: now,
                                heartRateAtCompletion: bpm > 0 ? bpm : nil)
            set.loadKind = kind
            set.partials = input.partials ?? (input.repeatLast ? old?.partials : nil)
            set.assisted = input.assisted ?? (input.repeatLast ? old?.assisted : nil)
            set.rir = input.rir
            set.rpe = input.rpe
            set.seconds = seconds
            set.metres = metres
            set.note = input.note
            set.side = input.side ?? (input.repeatLast ? old?.side : nil)
            set.method = method
            set.groupID = groupID
            try set.validate()
            s.loggedSets.append(set)
            s.currentSetIndex += 1
            s.pendingWeightKg = set.weightKg
            s.pendingReps = set.reps
            s.pendingKind = kind
            s.hasPendingLoad = !timed
            if let kind { s.exercises[s.currentExerciseIndex].loadKind = kind }
        }
        let continuesCircuit = exercise.circuitID != nil && s.exercises.last(where: { $0.circuitID == exercise.circuitID })?.id != exercise.id
        if s.skipNextRest == true || inputs.last?.skipRest == true || continuesCircuit {
            s.phase = .ready
        } else {
            let end = now.addingTimeInterval(Double(exercise.restSeconds))
            s.phase = .resting(startedAt: now, endsAt: end)
            s.loggedSets[s.loggedSets.count - 1].restUntil = end
        }
        s.skipNextRest = nil
        return Array(s.loggedSets[start...])
    }

    static func correct(_ change: SetInput, in s: inout StrengthSessionData) throws -> LoggedSet {
        guard var set = s.lastHere else { throw CoachError("There’s no set here to correct.") }
        if set.method == .unilateral {
            guard let side = change.side,
                  let matching = s.loggedSets.last(where: { $0.groupID == set.groupID && $0.side == side }) else {
                throw CoachError("Which side? Say “Actually, left nine” or “Actually, right ten”.")
            }
            set = matching
        } else if let side = change.side { set.side = side }
        if let reps = change.reps { set.reps = reps }
        if let kind = change.kind {
            set.loadKind = kind
            if kind == .bodyweight { set.weightKg = 0 }
        }
        if let weight = change.weightKg { set.weightKg = weight }
        if let value = change.type { set.type = value }
        if let value = change.rir { set.rir = value }
        if let value = change.rpe { set.rpe = value }
        if let value = change.partials { set.partials = value }
        if let value = change.assisted { set.assisted = value }
        if let value = change.note { set.note = value }
        if let value = change.seconds { set.seconds = value }
        if let value = change.metres { set.metres = value }
        try replace(set, in: &s)
        return set
    }

    static func replace(_ set: LoggedSet, in s: inout StrengthSessionData) throws {
        guard let i = s.loggedSets.firstIndex(where: { $0.id == set.id }),
              s.loggedSets[i].exerciseIndex == set.exerciseIndex, s.loggedSets[i].exerciseTemplateID == set.exerciseTemplateID else {
            throw CoachError("That set changed. Open it again.")
        }
        try set.validate()
        s.loggedSets[i] = set
        try TrainingHistory.reconcileGroups(&s.loggedSets)
        if s.lastHere?.id == set.id {
            s.pendingKind = set.loadKind
            s.pendingReps = set.reps
            s.pendingWeightKg = set.weightKg
            s.exercises[s.currentExerciseIndex].loadKind = set.loadKind
            s.hasPendingLoad = true
        }
    }

    static func remove(_ id: UUID, in s: inout StrengthSessionData) throws {
        guard let index = s.loggedSets.firstIndex(where: { $0.id == id }) else { throw CoachError("Set no longer available.") }
        let removed = s.loggedSets.remove(at: index)
        if index == s.loggedSets.count {
            s.phase = .ready
        }
        var count = 0
        for i in s.loggedSets.indices where s.loggedSets[i].exerciseIndex == removed.exerciseIndex {
            s.loggedSets[i].setIndex = count
            count += 1
        }
        try TrainingHistory.reconcileGroups(&s.loggedSets)
        if removed.exerciseIndex == s.currentExerciseIndex {
            s.refreshTargets()
        }
    }

    static func editExercise(_ id: UUID, title: String, notes: String?, restSeconds: Int,
                             in s: inout StrengthSessionData) throws {
        guard let index = s.exercises.firstIndex(where: { $0.id == id }) else { throw CoachError("Exercise no longer available.") }
        let title = try TrainingHistory.name(title)
        let key = TrainingHistory.key(title)
        guard (15...600).contains(restSeconds), (notes?.count ?? 0) <= 4000 else {
            throw CoachError("Check the rest duration and exercise notes.")
        }
        let newKey = TrainingHistory.key(s.exercises[index].title) != key
        guard !newKey || !s.exercises.contains(where: { TrainingHistory.key($0.title) == key }) else {
            throw CoachError("That exercise is already in this workout.")
        }
        s.exercises[index].title = title
        s.exercises[index].notes = notes
        if s.exercises[index].restSeconds != restSeconds { s.exercises[index].restOverrideSeconds = restSeconds }
        s.exercises[index].restSeconds = restSeconds
        if newKey { s.exercises[index].exerciseTemplateID = "local:" + key }
        for i in s.loggedSets.indices where s.loggedSets[i].exerciseIndex == index {
            s.loggedSets[i].exerciseTitle = title
            s.loggedSets[i].exerciseTemplateID = s.exercises[index].exerciseTemplateID
        }
    }
}

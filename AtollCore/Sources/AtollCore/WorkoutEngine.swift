import Foundation

public enum WorkoutOperation: Codable, Hashable, Sendable {
    case action(WorkoutAction)
    case command(CoachCommand)
    case editSet(LoggedSet)
}

public struct WorkoutTransition: Sendable {
    public var state: WorkoutSessionState
    public var preferences: WorkoutPreferences
    public var effects: [WorkoutSideEffect] = []
    public var reply: String? = nil
    public var duplicate = false

    var requiresSave: Bool {
        effects.contains {
            switch $0 {
            case .persistActiveSession, .clearActiveSession, .persistCompletedWorkout: return true
            default: return false
            }
        }
    }

    mutating func perform(_ action: WorkoutAction, now: Date) {
        effects = WorkoutSessionReducer.reduce(state: &state, action: action, preferences: preferences, now: now)
    }

    /// Candidate state stays private to the transaction until the store commits.
    static func prepare(_ operation: WorkoutOperation, state: WorkoutSessionState, preferences: WorkoutPreferences,
                        history: [CompletedWorkoutRecord], now: Date) throws -> Self {
        var change = Self(state: state, preferences: preferences)
        var checkpoint = true
        switch operation {
        case .action(let action):
            change.perform(action, now: now)
            switch action {
            case .restTimerExpired, .restoreSession, .adjustReps, .adjustWeight, .setWeight, .setReps:
                checkpoint = false
            default: break
            }
        case .command(let command):
            try change.handle(command, history: history, now: now)
            switch command {
            case .undo, .defaultRest, .exerciseRest, .heavyCompoundRest: checkpoint = false
            default: break
            }
        case .editSet(let set):
            guard var session = state.activeSession, var strength = session.strength else { throw CoachError("No workout open.") }
            try StrengthTools.replace(set, in: &strength)
            session.strength = strength
            change.state = .active(session)
            change.effects = StrengthTools.effects(session)
        }
        if change.requiresSave, case .active(var updated) = change.state {
            if checkpoint, let previous = state.activeSession, previous.id == updated.id,
               previous.strength != updated.strength || previous.notes != updated.notes || previous.title != updated.title {
                if let old = previous.strength {
                    updated.undoHistory = Array(((previous.undoHistory ?? []) + [old]).suffix(12))
                }
                let info = ActiveWorkoutSession.UndoInfo(title: previous.title, notes: previous.notes)
                updated.undoInfo = Array(((previous.undoInfo ?? []) + [info]).suffix(12))
            }
            // A cold intent can hold the revision displayed on the Lock Screen
            // while a simultaneous relaunch only reconnects monitoring.
            if case .action(.restoreSession(let restored)) = operation, restored.strength == updated.strength {
                updated.revision = restored.revision
            } else {
                updated.revision = UUID()
            }
            change.state = .active(updated)
            change.effects = change.effects.map { if case .persistActiveSession = $0 { return .persistActiveSession(updated) }; return $0 }
        }
        return change
    }

    private mutating func handle(_ command: CoachCommand, history: [CompletedWorkoutRecord], now: Date) throws {
        let unit = preferences.weightUnit
        if try handlePreference(command, now: now) { return }
        switch command {
        case let .start(title, exercise):
            guard !state.isActive else { throw CoachError("A workout is already running.") }
            perform(.start(.quickStrength(title: try TrainingHistory.name(title))), now: now)
            if let exercise, var session = state.activeSession, var strength = session.strength {
                reply = try select(exercise, in: &strength, history: history)
                session.strength = strength
                state = .active(session)
            } else { reply = "Started. Which exercise?" }
            return
        case .finish:
            guard state.isActive else { throw CoachError("No workout is running.") }
            perform(.finishWorkout, now: now)
            reply = "Workout saved."
            if let record = state.summaryRecord, preferences.showSpokenSummary == true, preferences.quietMode != true {
                let duration = Int(record.activeDurationSeconds / 60)
                let sets = record.kind == .strength ? "\(record.loggedSets.count) sets in " : ""
                reply = "Workout saved. \(sets)\(duration) minutes."
            }
            return
        case .summary:
            if let active = state.activeSession {
                let minutes = Int(active.activeDurationSeconds(at: now) / 60)
                reply = "\(active.title). \(active.strength?.loggedSets.count ?? 0) sets in \(minutes) minutes."
            } else if let recent = history.first {
                reply = "\(recent.title), \(recent.loggedSets.count) sets in \(Int(recent.activeDurationSeconds / 60)) minutes."
            } else { reply = "No workouts yet." }
            return
        case .heartRate:
            if let session = state.activeSession, session.recentBPM(at: now) != nil {
                reply = "\(session.hrCurrentBPM) beats per minute. Average \(session.hrAverageBPM)."
            } else { reply = "No recent heart rate reading." }
            return
        case .clarify(let message):
            reply = message
            return
        case .pauseVoice, .stopSpeaking: return
        default: break
        }

        guard var session = state.activeSession else { throw CoachError("Start a workout first.") }
        switch command {
        case .renameWorkout(let title):
            session.title = try TrainingHistory.name(title)
            reply = "Renamed to \(session.title)."
        case .workoutNote(let note):
            let combined = [session.notes, note].compactMap { $0 }.joined(separator: "\n")
            guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, combined.count <= 4000 else {
                throw CoachError("Use a short workout note.")
            }
            session.notes = combined
            reply = "Noted."
        case .undo where session.strength == nil:
            guard let info = session.undoInfo?.popLast() else { throw CoachError("Nothing left to undo.") }
            session.title = info.title
            session.notes = info.notes
            reply = "Undone."
        default: break
        }
        if reply != nil {
            state = .active(session)
            effects = StrengthTools.effects(session)
            return
        }
        guard var s = session.strength else { throw CoachError("Start a strength workout first.") }
        switch command {
        case let .editExercise(id, title, notes, restSeconds):
            try StrengthTools.editExercise(id, title: title, notes: notes, restSeconds: restSeconds, in: &s)
            reply = "Updated \(title)."
        case .deleteSet(let id):
            try StrengthTools.remove(id, in: &s)
            reply = "Set deleted."
        case .select(let name):
            reply = try select(name, in: &s, history: history)
        case .renameExercise(let name):
            reply = try StrengthTools.select(name, in: &s, preferences: preferences, history: history, rename: true)
        case let .link(name, method):
            guard let previous = s.currentExercise, method == .superset || method == .giant else {
                throw CoachError("Choose the first exercise to pair.")
            }
            let firstIndex = s.currentExerciseIndex
            let id = previous.circuitID ?? UUID()
            reply = try select(name, in: &s, history: history)
            guard s.currentExerciseIndex != firstIndex else { throw CoachError("Which other exercise?") }
            guard s.currentExercise?.circuitID == nil || s.currentExercise?.circuitID == id else {
                throw CoachError("That exercise is already paired.")
            }
            s.exercises[firstIndex].circuitID = id
            s.exercises[s.currentExerciseIndex].circuitID = id
            for i in s.exercises.indices where s.exercises[i].circuitID == id { s.exercises[i].circuitMethod = method }
        case .set(let input) where input.reps == nil && input.seconds == nil && input.metres == nil && input.moreReps == nil && !input.repeatLast:
            guard let exercise = s.currentExercise else { throw CoachError("Which exercise?") }
            let kind = input.kind ?? s.pendingKind ?? exercise.loadKind
            guard let weight = input.weightKg ?? (kind == .bodyweight ? 0 : nil), (0...2000).contains(weight),
                  weight == 0 || kind != .bodyweight else { throw CoachError("What weight and reps?") }
            s.hasPendingLoad = true
            s.pendingWeightKg = weight
            s.pendingReps = 0
            s.pendingKind = kind
            reply = "\(kind?.load(weight, unit: unit) ?? unit.formatWeight(kg: weight)). How many reps?"
        case .set, .group:
            let inputs: [SetInput]
            let method: SetMethod?
            if case let .group(group, link) = command {
                inputs = group
                method = link
            } else if case .set(let input) = command {
                inputs = [input]
                method = nil
            } else { throw CoachError("Which set?") }
            let sets = try StrengthTools.log(inputs, method: method, in: &s, bpm: session.recentBPM(at: now) ?? 0, now: now)
            reply = preferences.quietMode == true ? "Logged." : "Logged. " + sets.map { $0.display(unit: unit) }.joined(separator: ", ") + "."
            if preferences.announcePRs == true, preferences.quietMode != true, sets.count == 1, let set = sets.first {
                let past = TrainingHistory.matches(set.exerciseTitle, history: history).flatMap { $0 }
                if TrainingHistory.isRepRecord(set, earlier: past + s.loggedSets.dropLast()) {
                    reply = (reply ?? "") + " Rep record at this load."
                }
            }
        case .correct(let input):
            let set = try StrengthTools.correct(input, in: &s)
            reply = "Updated. \(set.display(unit: unit))."
        case .deleteLast:
            guard !s.loggedSets.isEmpty else { throw CoachError("No sets to delete.") }
            perform(.undoLastSet, now: now)
            reply = "Last set deleted."
            return
        case .undo:
            guard let last = session.undoHistory?.popLast() else { throw CoachError("Nothing left to undo.") }
            s = last
            s.applyRestPreferences(preferences)
            if let info = session.undoInfo?.popLast() {
                session.title = info.title
                session.notes = info.notes
            }
            if let end = s.phase.restEndsAt, end <= now { s.phase = .ready }
            if let current = s.currentExercise {
                let count = s.loggedSets.count
                reply = "Undone — back to \(current.title) (\(count) \(count == 1 ? "set" : "sets") logged)."
            } else {
                reply = "Undone."
            }
        case let .rest(seconds, extend):
            guard (1...3600).contains(seconds) else { throw CoachError("How many seconds, up to an hour?") }
            let start: Date
            let base: Date
            if extend, case let .resting(began, end) = s.phase, end > now {
                start = began
                base = end
            } else {
                start = now
                base = now
            }
            let end = base.addingTimeInterval(Double(seconds))
            s.phase = .resting(startedAt: start, endsAt: end)
            if !s.loggedSets.isEmpty { s.loggedSets[s.loggedSets.count - 1].restUntil = end }
            reply = extend ? "Added \(seconds) seconds." : "\(seconds) seconds."
        case .skipRest, .noRest:
            let resting = s.phase.isResting
            s.phase = .ready
            s.skipNextRest = command == .noRest && !resting
            if resting && !s.loggedSets.isEmpty { s.loggedSets[s.loggedSets.count - 1].restUntil = nil }
            reply = "No rest."
        case .restRemaining:
            let seconds = max(0, Int(ceil(s.phase.restEndsAt?.timeIntervalSince(now) ?? 0)))
            reply = seconds > 0 ? "\(seconds) seconds left." : "No rest running."
            return
        case .history, .progress:
            guard let title = s.currentExercise?.title else { throw CoachError("Which exercise?") }
            let matches = TrainingHistory.matches(title, history: history)
            if let last = matches.first {
                reply = "Last time, \(TrainingHistory.performance(last, unit: unit))."
                if command == .progress, matches.count > 1 {
                    reply = (reply ?? "") + " Before that, \(TrainingHistory.performance(matches[1], unit: unit))."
                }
            } else { reply = "No earlier sets for \(title)." }
            return
        case .previousNotes:
            guard let current = s.currentExercise else { throw CoachError("Which exercise?") }
            let key = TrainingHistory.key(current.title)
            for record in history {
                let notes = record.exercises.filter { TrainingHistory.key($0.title) == key }.compactMap(\.notes)
                    + record.loggedSets.filter { TrainingHistory.key($0.exerciseTitle) == key }.compactMap(\.note)
                if !notes.isEmpty {
                    reply = String(notes.prefix(3).joined(separator: ". ").prefix(300))
                    return
                }
            }
            reply = "No earlier notes for \(current.title)."
            return
        case .note(let text):
            guard s.currentExercise != nil, (1...1000).contains(text.count) else { throw CoachError("Which exercise is this for?") }
            let notes = [s.currentExercise?.notes, text].compactMap { $0 }
            s.exercises[s.currentExerciseIndex].notes = notes.joined(separator: "\n")
            reply = "Noted."
        default: throw CoachError("Please try that again.")
        }
        session.strength = s
        state = .active(session)
        effects = StrengthTools.effects(session)
    }

    private mutating func select(_ name: String, in s: inout StrengthSessionData,
                                 history: [CompletedWorkoutRecord]) throws -> String {
        let count = s.exercises.count
        let response = try StrengthTools.select(name, in: &s, preferences: preferences, history: history)
        guard count != s.exercises.count, let exercise = s.currentExercise else { return response }
        let key = TrainingHistory.key(exercise.title)
        guard let reminder = preferences.exerciseReminders?.removeValue(forKey: key) else { return response }
        // Deliver once on the next occurrence, even when the person selects
        // manually or prefers silence. The written cue survives a relaunch.
        s.exercises[s.currentExerciseIndex].notes = "Reminder: \(reminder)"
        return preferences.quietMode == true ? response : "\(response) Reminder, \(reminder)."
    }

    private mutating func handlePreference(_ command: CoachCommand, now: Date) throws -> Bool {
        switch command {
        case let .alias(from, to):
            let key = TrainingHistory.key(try TrainingHistory.name(from))
            var aliases = preferences.exerciseAliases ?? [:]
            aliases[key] = try TrainingHistory.name(to)
            preferences.exerciseAliases = aliases
            reply = "I’ll use \(to) for \(from)."
        case .defaultRest(let value), .heavyCompoundRest(let value), .exerciseRest(let value, _):
            guard (15...600).contains(value) else { throw CoachError("Choose a rest between 15 seconds and ten minutes.") }
            if case .exerciseRest(_, let name) = command {
                guard let title = name ?? state.activeSession?.strength?.currentExercise?.title else {
                    throw CoachError("Which exercise is that rest for?")
                }
                let resolved = preferences.exerciseAliases?[TrainingHistory.key(title)] ?? title
                let key = TrainingHistory.key(try TrainingHistory.name(resolved))
                var rests = preferences.exerciseRestSeconds ?? [:]
                rests[key] = value
                preferences.exerciseRestSeconds = rests
                reply = "\(value) seconds for \(resolved)."
            } else if case .heavyCompoundRest = command {
                preferences.heavyCompoundRestSeconds = value
                reply = "\(value) seconds for common compound lifts."
            } else {
                preferences.defaultRestSeconds = value
                reply = "Default rest is \(value) seconds."
            }
            if var session = state.activeSession, var s = session.strength {
                s.applyRestPreferences(preferences)
                session.strength = s
                state = .active(session)
                effects = StrengthTools.effects(session)
            }
        case .unit(let unit):
            preferences.weightUnit = unit
            reply = unit == .kg ? "Using kilos." : "Using pounds."
        case .quiet(let enabled):
            preferences.quietMode = enabled
            reply = enabled ? "Quiet mode on." : "Quiet mode off."
        case .announcePRs(let enabled):
            preferences.announcePRs = enabled
            reply = enabled ? "Record reminders on." : "Record reminders off."
        case .announceRest(let enabled):
            preferences.announceRest = enabled
            reply = enabled ? "Rest reminders on." : "Rest reminders off."
        case .reminder(let text):
            guard let current = state.activeSession?.strength?.currentExercise else {
                throw CoachError("Select the exercise for this reminder.")
            }
            guard (1...240).contains(text.count) else { throw CoachError("Give me a short reminder.") }
            var reminders = preferences.exerciseReminders ?? [:]
            reminders[TrainingHistory.key(current.title)] = text
            preferences.exerciseReminders = reminders
            reply = "I’ll remind you next time on \(current.title)."
        case let .remember(category, text):
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...512).contains(line.count) else { throw CoachError("Give me a short note to remember.") }
            var notes = preferences.coachingNotes ?? []
            if !notes.contains(where: { $0.category == category && $0.text.caseInsensitiveCompare(line) == .orderedSame }) {
                notes.append(CoachingNote(category: category, text: line, date: now))
                preferences.coachingNotes = notes
            }
            reply = "Saved as a \(category.rawValue)."
        case .memory:
            let items = (preferences.coachingNotes ?? []).suffix(4).map { "\($0.category.rawValue.capitalized): \($0.text)" }
            reply = items.isEmpty ? "No coaching notes yet. Your default rest is \(preferences.defaultRestSeconds) seconds."
                : String(items.joined(separator: "\n").prefix(500))
        default: return false
        }
        return true
    }
}

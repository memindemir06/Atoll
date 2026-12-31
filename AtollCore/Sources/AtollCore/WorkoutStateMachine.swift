import Foundation

/// Top-level workout session state machine state.
public enum WorkoutSessionState: Codable, Hashable, Sendable {
    case idle
    case active(ActiveWorkoutSession)
    case summary(CompletedWorkoutRecord)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var activeSession: ActiveWorkoutSession? {
        if case .active(let session) = self { return session }
        return nil
    }

    public var summaryRecord: CompletedWorkoutRecord? {
        if case .summary(let record) = self { return record }
        return nil
    }

    public func toolSummary() -> WorkoutToolSummary {
        switch self {
        case .idle:
            return WorkoutToolSummary(stateKind: "idle")
        case .summary(let record):
            return WorkoutToolSummary(
                stateKind: "summary",
                workoutTitle: record.title,
                currentBPM: record.averageBPM,
                zone: HeartRateZone.resting.title
            )
        case .active(let session):
            if let s = session.strength {
                return WorkoutToolSummary(
                    stateKind: "active_strength",
                    workoutTitle: session.title,
                    currentExercise: s.currentExercise?.title,
                    setProgress: s.progressLabel,
                    weightKg: s.pendingWeightKg,
                    reps: s.pendingReps,
                    isResting: s.phase.isResting,
                    restEndsAt: s.phase.restEndsAt,
                    isPaused: false,
                    currentBPM: session.hrCurrentBPM,
                    zone: session.hrZone.title
                )
            }
            return WorkoutToolSummary(
                stateKind: session.kind == .run ? "active_run" : "active_cardio",
                workoutTitle: session.title,
                isResting: false,
                isPaused: session.cardio?.phase.isPaused ?? false,
                currentBPM: session.hrCurrentBPM,
                zone: session.hrZone.title
            )
        }
    }
}

/// Pure, deterministic workout session state machine reducer.
/// Single source of truth for every workout transition and side effect.
public enum WorkoutSessionReducer {

    @discardableResult
    public static func reduce(
        state: inout WorkoutSessionState,
        action: WorkoutAction,
        preferences: WorkoutPreferences = .default,
        now: Date = Date()
    ) -> [WorkoutSideEffect] {
        switch action {

        // MARK: - Lifecycle

        case .start(let request):
            guard !state.isActive else { return [] }
            let session = makeInitialSession(for: request, preferences: preferences, now: now)
            state = .active(session)
            return [
                .connectSensor,
                .persistActiveSession(session),
                .startLiveActivity
            ]

        case .restoreSession(let restored):
            var session = restored
            // The summary survives a restart. A live reading requires a fresh sensor sample.
            session.hrConnectionState = .disconnected
            session.hrCurrentBPM = 0
            session.hrZone = .resting
            session.lastHRSampleAt = nil
            session.batteryLevel = nil
            var effects: [WorkoutSideEffect] = [.connectSensor]

            // If a rest timer expired while the app was terminated, transition cleanly to ready.
            if var strength = session.strength,
               case .resting(_, let endsAt) = strength.phase {
                if endsAt <= now {
                    strength.phase = .ready
                    session.strength = strength
                } else {
                    effects.append(.scheduleRestExpiry(endsAt: endsAt))
                }
            }

            state = .active(session)
            effects.append(.persistActiveSession(session))
            effects.append(.startLiveActivity)
            return effects

        case .discardWorkout:
            guard state.isActive else { return [] }
            state = .idle
            return [.cancelRestExpiry, .disconnectSensor, .endLiveActivity, .clearActiveSession]

        case .finishWorkout:
            guard case .active(let session) = state else { return [] }
            let duration = session.activeDurationSeconds(at: now)
            let loggedSets = session.strength?.loggedSets ?? []
            let exercises = session.strength?.exercises ?? []
            let volume = session.strength?.totalVolumeKg ?? 0
            let shouldUploadToHevy = session.strength?.routineID != nil && !loggedSets.isEmpty && !exercises.contains { $0.exerciseTemplateID.hasPrefix("local:") }

            var record = CompletedWorkoutRecord(
                id: session.id,
                kind: session.kind,
                title: session.title,
                startedAt: session.startedAt,
                endedAt: now,
                activeDurationSeconds: duration,
                averageBPM: session.hrAverageBPM,
                maxBPM: session.hrMaxBPM,
                minBPM: session.hrMinBPM,
                exercises: exercises,
                loggedSets: loggedSets,
                totalVolumeKg: volume,
                syncState: shouldUploadToHevy ? .pending : .notApplicable
            )

            record.notes = session.notes
            state = .summary(record)

            var effects: [WorkoutSideEffect] = [
                .cancelRestExpiry,
                .disconnectSensor,
                .endLiveActivity,
                .clearActiveSession,
                .persistCompletedWorkout(record)
            ]
            if shouldUploadToHevy {
                effects.append(.enqueueHevyUpload(record))
            }
            return effects

        case .dismissSummary:
            guard case .summary = state else { return [] }
            state = .idle
            return []

        case .markSyncState(let workoutID, let syncState):
            if case .summary(var record) = state, record.id == workoutID {
                record.syncState = syncState
                state = .summary(record)
            }
            return []

        // MARK: - Strength Controls

        case .adjustWeight(let deltaKg):
            return mutateStrength(&state) { strength in
                strength.pendingWeightKg = min(2000, max(0, ((strength.pendingWeightKg + deltaKg) * 100).rounded() / 100))
                strength.hasPendingLoad = true
                return []
            }

        case .setWeight(let weightKg):
            return mutateStrength(&state) { strength in
                strength.pendingWeightKg = min(2000, max(0, weightKg))
                strength.hasPendingLoad = true
                return []
            }

        case .adjustReps(let delta):
            return mutateStrength(&state) { strength in
                strength.pendingReps = min(1000, max(0, strength.pendingReps + min(1000, max(-1000, delta))))
                return []
            }

        case .setReps(let reps):
            return mutateStrength(&state) { strength in
                strength.pendingReps = min(1000, max(0, reps))
                return []
            }

        case .logSet:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard let exercise = strength.currentExercise, strength.pendingReps > 0 else { return [] }
            if exercise.sets.isEmpty {
                let input = SetInput(weightKg: strength.pendingWeightKg, kind: strength.pendingKind, reps: strength.pendingReps)
                guard (try? StrengthTools.log([input], method: nil, in: &strength, bpm: session.recentBPM(at: now) ?? 0, now: now)) != nil else { return [] }
                session.strength = strength
                state = .active(session)
                return StrengthTools.effects(session)
            }

            // If user logs while still resting, allow immediate logging and cancel old rest timer.
            let setType = strength.currentPlannedSet?.type ?? .normal
            let logged = LoggedSet(
                exerciseIndex: strength.currentExerciseIndex,
                exerciseTemplateID: exercise.exerciseTemplateID,
                exerciseTitle: exercise.title,
                setIndex: strength.currentSetIndex,
                type: setType,
                weightKg: strength.pendingWeightKg,
                reps: strength.pendingReps,
                completedAt: now,
                heartRateAtCompletion: session.recentBPM(at: now)
            )
            strength.loggedSets.append(logged)

            var effects: [WorkoutSideEffect] = [.cancelRestExpiry]

            // Advance to next set in this exercise, or next exercise, or completedAllExercises.
            let nextSetIndex = strength.currentSetIndex + 1
            if nextSetIndex < exercise.sets.count {
                strength.currentSetIndex = nextSetIndex
                let nextPlanned = exercise.sets[nextSetIndex]
                // Keep the weight/reps just performed if next planned has 0, otherwise use planned or carry over
                if nextPlanned.targetWeightKg > 0 {
                    strength.pendingWeightKg = nextPlanned.targetWeightKg
                }
                if nextPlanned.targetReps > 0 {
                    strength.pendingReps = nextPlanned.targetReps
                }
                let restSeconds = exercise.restSeconds > 0 ? exercise.restSeconds : strength.defaultRestSeconds
                let endsAt = now.addingTimeInterval(TimeInterval(restSeconds))
                strength.phase = .resting(startedAt: now, endsAt: endsAt)
                strength.loggedSets[strength.loggedSets.count - 1].restUntil = endsAt
                effects.append(.scheduleRestExpiry(endsAt: endsAt))
            } else if strength.currentExerciseIndex + 1 < strength.exercises.count {
                strength.currentExerciseIndex += 1
                strength.currentSetIndex = 0
                syncPendingTargets(for: &strength)
                let restSeconds = exercise.restSeconds > 0 ? exercise.restSeconds : strength.defaultRestSeconds
                let endsAt = now.addingTimeInterval(TimeInterval(restSeconds))
                strength.phase = .resting(startedAt: now, endsAt: endsAt)
                strength.loggedSets[strength.loggedSets.count - 1].restUntil = endsAt
                effects.append(.scheduleRestExpiry(endsAt: endsAt))
            } else {
                strength.phase = .completedAllExercises
            }

            session.strength = strength
            state = .active(session)
            effects.append(.persistActiveSession(session))
            effects.append(.updateLiveActivity(force: true))
            return effects

        case .undoLastSet:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard var last = strength.loggedSets.popLast() else { return [] }
            // A pair, drop sequence or rest-pause group is one linked effort.
            // Undoing a single voice turn is separately supported by .command(.undo).
            if let group = last.groupID {
                while let preceding = strength.loggedSets.last, preceding.groupID == group {
                    last = preceding
                    strength.loggedSets.removeLast()
                }
            }

            strength.currentExerciseIndex = min(last.exerciseIndex, max(0, strength.exercises.count - 1))
            strength.currentSetIndex = last.setIndex
            strength.pendingWeightKg = last.weightKg
            strength.pendingReps = last.reps
            strength.pendingKind = last.loadKind
            strength.hasPendingLoad = last.reps > 0
            strength.phase = .ready

            session.strength = strength
            state = .active(session)
            return [
                .cancelRestExpiry,
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .extendRest(let seconds):
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            let delta = min(3600, max(1, seconds))
            let newEnd: Date
            switch strength.phase {
            case .resting(let startedAt, let endsAt):
                let base = max(endsAt, now)
                newEnd = base.addingTimeInterval(TimeInterval(delta))
                strength.phase = .resting(startedAt: startedAt, endsAt: newEnd)
            case .ready, .completedAllExercises:
                newEnd = now.addingTimeInterval(TimeInterval(delta))
                strength.phase = .resting(startedAt: now, endsAt: newEnd)
            }
            if !strength.loggedSets.isEmpty { strength.loggedSets[strength.loggedSets.count - 1].restUntil = newEnd }
            session.strength = strength
            state = .active(session)
            return [
                .scheduleRestExpiry(endsAt: newEnd),
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .skipRest:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard strength.phase.isResting else { return [] }
            strength.phase = .ready
            if !strength.loggedSets.isEmpty { strength.loggedSets[strength.loggedSets.count - 1].restUntil = nil }
            session.strength = strength
            state = .active(session)
            return [
                .cancelRestExpiry,
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .restTimerExpired:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard case .resting(_, let endsAt) = strength.phase, endsAt <= now.addingTimeInterval(0.5) else {
                return []
            }
            strength.phase = .ready
            session.strength = strength
            state = .active(session)
            return [
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .nextExercise, .skipExercise:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard strength.currentExerciseIndex + 1 < strength.exercises.count else { return [] }
            strength.currentExerciseIndex += 1
            strength.currentSetIndex = nextUnloggedSetIndex(in: strength, exerciseIndex: strength.currentExerciseIndex)
            strength.phase = .ready
            syncPendingTargets(for: &strength)
            session.strength = strength
            state = .active(session)
            return [
                .cancelRestExpiry,
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .previousExercise:
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            guard strength.currentExerciseIndex > 0 else { return [] }
            strength.currentExerciseIndex -= 1
            strength.currentSetIndex = nextUnloggedSetIndex(in: strength, exerciseIndex: strength.currentExerciseIndex)
            strength.phase = .ready
            syncPendingTargets(for: &strength)
            session.strength = strength
            state = .active(session)
            return [
                .cancelRestExpiry,
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        case .addQuickExercise(let templateID, let title, let targetSets, let weightKg, let reps, let restSeconds):
            guard case .active(var session) = state, var strength = session.strength else { return [] }
            let count = min(100, max(1, targetSets))
            let sets = (1...count).map { num in
                PlannedSet(setNumber: num, type: .normal, targetWeightKg: weightKg, targetReps: reps)
            }
            let plan = StrengthExercisePlan(
                exerciseTemplateID: templateID,
                title: title,
                restSeconds: restSeconds,
                sets: sets
            )
            strength.exercises.append(plan)
            if strength.phase == .completedAllExercises || strength.exercises.count == 1 {
                strength.currentExerciseIndex = strength.exercises.count - 1
                strength.currentSetIndex = 0
                strength.phase = .ready
                syncPendingTargets(for: &strength)
            }
            session.strength = strength
            state = .active(session)
            return [
                .persistActiveSession(session),
                .updateLiveActivity(force: true)
            ]

        // MARK: - Cardio / Run Controls

        case .pauseCardio:
            return mutateCardio(&state, now: now) { cardio in
                guard !cardio.phase.isPaused else { return false }
                cardio.accumulatedActiveSeconds = cardio.elapsedSeconds(at: now)
                cardio.phase = .paused(pausedAt: now)
                return true
            }

        case .resumeCardio:
            return mutateCardio(&state, now: now) { cardio in
                guard cardio.phase.isPaused else { return false }
                cardio.lastResumedAt = now
                cardio.phase = .running
                return true
            }

        case .toggleCardioPause:
            guard case .active(let session) = state, let cardio = session.cardio else { return [] }
            return reduce(
                state: &state,
                action: cardio.phase.isPaused ? .resumeCardio : .pauseCardio,
                preferences: preferences,
                now: now
            )

        // MARK: - Sensor Telemetry (Only recorded while active — zero 24/7 monitoring!)

        case .heartRateUpdated(let measurement):
            guard case .active(var session) = state else { return [] }
            guard measurement.timestamp >= session.startedAt,
                  measurement.timestamp >= (session.lastHRSampleAt ?? session.startedAt),
                  (0..<12).contains(now.timeIntervalSince(measurement.timestamp)) else { return [] }
            session.sensorContactDetected = measurement.sensorContact.isUsable
            session.lastHRSampleAt = measurement.timestamp
            if session.hrConnectionState == .signalStale || session.hrConnectionState == .reconnecting {
                session.hrConnectionState = .connected
            }

            if measurement.bpm > 0 && measurement.sensorContact.isUsable {
                session.hrCurrentBPM = measurement.bpm
                if session.hrSampleCount == 0 {
                    session.hrMinBPM = measurement.bpm
                    session.hrMaxBPM = measurement.bpm
                } else {
                    session.hrMinBPM = min(session.hrMinBPM, measurement.bpm)
                    session.hrMaxBPM = max(session.hrMaxBPM, measurement.bpm)
                }
                session.hrSumBPM += measurement.bpm
                session.hrSampleCount += 1
                session.hrAverageBPM = Int((Double(session.hrSumBPM) / Double(session.hrSampleCount)).rounded())
                session.hrZone = HeartRateZone.classify(bpm: measurement.bpm, configuration: preferences.hrZones)
            } else {
                session.hrCurrentBPM = 0
                session.hrZone = .resting
            }

            state = .active(session)
            return [.updateLiveActivity(force: false)]

        case .connectionStateChanged(let newState):
            guard case .active(var session) = state else { return [] }
            guard session.hrConnectionState != newState else { return [] }
            session.hrConnectionState = newState
            if newState != .connected {
                session.hrCurrentBPM = 0
                session.hrZone = .resting
                session.lastHRSampleAt = nil
                session.batteryLevel = nil
            }
            state = .active(session)
            return [.updateLiveActivity(force: true)]

        case .batteryLevelUpdated(let level):
            guard case .active(var session) = state else { return [] }
            session.batteryLevel = level
            state = .active(session)
            return [.updateLiveActivity(force: false)]

        case .sensorStaleDetected:
            guard case .active(var session) = state else { return [] }
            guard session.hrConnectionState == .connected else { return [] }
            session.hrConnectionState = .signalStale
            session.hrCurrentBPM = 0
            session.hrZone = .resting
            state = .active(session)
            return [.updateLiveActivity(force: true)]
        }
    }

    // MARK: - Private Helpers

    private static func makeInitialSession(
        for request: WorkoutStartRequest,
        preferences: WorkoutPreferences,
        now: Date
    ) -> ActiveWorkoutSession {
        switch request {
        case .hevyRoutine(let routine):
            let exercises = routine.exercises.isEmpty
                ? defaultQuickStrengthExercises(defaultRestSeconds: preferences.defaultRestSeconds)
                : routine.exercises
            let strength = StrengthSessionData(
                routineID: routine.id,
                exercises: exercises,
                defaultRestSeconds: preferences.defaultRestSeconds
            )
            return ActiveWorkoutSession(
                kind: .strength,
                title: routine.title,
                startedAt: now,
                strength: strength
            )

        case .quickStrength(let title, let defaultRestSeconds):
            let rest = defaultRestSeconds > 0 ? defaultRestSeconds : preferences.defaultRestSeconds
            let strength = StrengthSessionData(
                routineID: nil,
                exercises: [],
                pendingWeightKg: 0,
                pendingReps: 0,
                defaultRestSeconds: rest
            )
            return ActiveWorkoutSession(
                kind: .strength,
                title: title,
                startedAt: now,
                strength: strength
            )

        case .run(let title, let targetDurationSeconds):
            return ActiveWorkoutSession(
                kind: .run,
                title: title,
                startedAt: now,
                cardio: CardioSessionData(
                    phase: .running,
                    accumulatedActiveSeconds: 0,
                    lastResumedAt: now,
                    targetDurationSeconds: targetDurationSeconds
                )
            )

        case .cardio(let title, let targetDurationSeconds):
            return ActiveWorkoutSession(
                kind: .cardio,
                title: title,
                startedAt: now,
                cardio: CardioSessionData(
                    phase: .running,
                    accumulatedActiveSeconds: 0,
                    lastResumedAt: now,
                    targetDurationSeconds: targetDurationSeconds
                )
            )
        }
    }

    private static func defaultQuickStrengthExercises(defaultRestSeconds: Int) -> [StrengthExercisePlan] {
        [
            StrengthExercisePlan(
                exerciseTemplateID: "79D0BB3A",
                title: "Bench Press (Barbell)",
                restSeconds: defaultRestSeconds,
                sets: (1...3).map { PlannedSet(setNumber: $0, targetWeightKg: 60, targetReps: 8) }
            ),
            StrengthExercisePlan(
                exerciseTemplateID: "D04AC939",
                title: "Squat (Barbell)",
                restSeconds: defaultRestSeconds,
                sets: (1...3).map { PlannedSet(setNumber: $0, targetWeightKg: 80, targetReps: 8) }
            ),
            StrengthExercisePlan(
                exerciseTemplateID: "55E6546F",
                title: "Bent Over Row (Barbell)",
                restSeconds: defaultRestSeconds,
                sets: (1...3).map { PlannedSet(setNumber: $0, targetWeightKg: 60, targetReps: 10) }
            )
        ]
    }

    private static func mutateStrength(
        _ state: inout WorkoutSessionState,
        mutation: (inout StrengthSessionData) -> [WorkoutSideEffect]
    ) -> [WorkoutSideEffect] {
        guard case .active(var session) = state, var strength = session.strength else { return [] }
        var effects = mutation(&strength)
        session.strength = strength
        state = .active(session)
        effects.append(.persistActiveSession(session))
        effects.append(.updateLiveActivity(force: true))
        return effects
    }

    private static func mutateCardio(
        _ state: inout WorkoutSessionState,
        now: Date,
        mutation: (inout CardioSessionData) -> Bool
    ) -> [WorkoutSideEffect] {
        guard case .active(var session) = state, var cardio = session.cardio else { return [] }
        guard mutation(&cardio) else { return [] }
        session.cardio = cardio
        state = .active(session)
        return [
            .persistActiveSession(session),
            .updateLiveActivity(force: true)
        ]
    }

    private static func syncPendingTargets(for strength: inout StrengthSessionData) {
        if let planned = strength.currentPlannedSet {
            strength.pendingWeightKg = planned.targetWeightKg
            strength.pendingReps = planned.targetReps
        } else {
            strength.refreshTargets()
        }
    }

    private static func nextUnloggedSetIndex(in strength: StrengthSessionData, exerciseIndex: Int) -> Int {
        let loggedCount = strength.loggedSets.filter { $0.exerciseIndex == exerciseIndex }.count
        let total = strength.exercises.indices.contains(exerciseIndex)
            ? strength.exercises[exerciseIndex].sets.count
            : 1
        return total == 0 ? loggedCount : min(loggedCount, max(0, total - 1))
    }
}

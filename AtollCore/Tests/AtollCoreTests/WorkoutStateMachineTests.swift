import Foundation
import Testing
@testable import AtollCore

@Suite("Workout State Machine & Hevy Mapping Tests")
struct WorkoutStateMachineTests {

    private func sampleRoutine() -> WorkoutRoutine {
        WorkoutRoutine(
            id: "routine-push",
            title: "Push Day",
            exercises: [
                StrengthExercisePlan(
                    exerciseTemplateID: "BENCH-1",
                    title: "Bench Press",
                    restSeconds: 90,
                    sets: [
                        PlannedSet(setNumber: 1, type: .normal, targetWeightKg: 80, targetReps: 8, previous: PreviousSetPerformance(weightKg: 80, reps: 8)),
                        PlannedSet(setNumber: 2, type: .normal, targetWeightKg: 80, targetReps: 8, previous: PreviousSetPerformance(weightKg: 80, reps: 7))
                    ]
                ),
                StrengthExercisePlan(
                    exerciseTemplateID: "OHP-1",
                    title: "Overhead Press",
                    restSeconds: 60,
                    sets: [
                        PlannedSet(setNumber: 1, type: .normal, targetWeightKg: 50, targetReps: 10)
                    ]
                )
            ]
        )
    }

    @Test("Idle state ignores HR telemetry (no 24/7 monitoring)")
    func idleIgnoresHeartRate() {
        var state: WorkoutSessionState = .idle
        let effects = WorkoutSessionReducer.reduce(
            state: &state,
            action: .heartRateUpdated(HeartRateMeasurement(bpm: 135, sensorContact: .detected))
        )
        #expect(state == .idle)
        #expect(effects.isEmpty)
    }

    @Test("Strength lifecycle: start -> adjust -> log -> rest -> extend -> skip -> undo -> finish")
    func strengthFullLifecycle() {
        let t0 = Date(timeIntervalSince1970: 10_000)
        var state: WorkoutSessionState = .idle
        let routine = sampleRoutine()

        // 1. Start Hevy routine
        let startEffects = WorkoutSessionReducer.reduce(state: &state, action: .start(.hevyRoutine(routine)), now: t0)
        #expect(startEffects.contains(.connectSensor))
        #expect(startEffects.contains(.startLiveActivity))
        #expect(state.activeSession?.strength?.currentExercise?.title == "Bench Press")
        #expect(state.activeSession?.strength?.pendingWeightKg == 80)
        #expect(state.activeSession?.strength?.pendingReps == 8)
        #expect(state.activeSession?.strength?.phase == .ready)

        // 2. Adjust weight & reps
        _ = WorkoutSessionReducer.reduce(state: &state, action: .adjustWeight(deltaKg: 2.5), now: t0.addingTimeInterval(5))
        _ = WorkoutSessionReducer.reduce(state: &state, action: .adjustReps(delta: 1), now: t0.addingTimeInterval(6))
        #expect(state.activeSession?.strength?.pendingWeightKg == 82.5)
        #expect(state.activeSession?.strength?.pendingReps == 9)

        // 3. Log set 1 -> transitions automatically to resting for 90s and advances to set 2
        let tLog = t0.addingTimeInterval(30)
        let logEffects = WorkoutSessionReducer.reduce(state: &state, action: .logSet, now: tLog)
        #expect(state.activeSession?.strength?.loggedSets.count == 1)
        #expect(state.activeSession?.strength?.loggedSets.first?.weightKg == 82.5)
        #expect(state.activeSession?.strength?.loggedSets.first?.reps == 9)
        #expect(state.activeSession?.strength?.currentSetIndex == 1)
        #expect(state.activeSession?.strength?.phase == .resting(startedAt: tLog, endsAt: tLog.addingTimeInterval(90)))
        #expect(logEffects.contains(.scheduleRestExpiry(endsAt: tLog.addingTimeInterval(90))))

        // 4. Extend rest by +30s
        let extEffects = WorkoutSessionReducer.reduce(state: &state, action: .extendRest(seconds: 30), now: tLog.addingTimeInterval(10))
        #expect(state.activeSession?.strength?.phase.restEndsAt == tLog.addingTimeInterval(120))
        #expect(extEffects.contains(.scheduleRestExpiry(endsAt: tLog.addingTimeInterval(120))))

        // 5. Skip rest -> immediately back to ready
        let skipEffects = WorkoutSessionReducer.reduce(state: &state, action: .skipRest, now: tLog.addingTimeInterval(20))
        #expect(state.activeSession?.strength?.phase == .ready)
        #expect(skipEffects.contains(.cancelRestExpiry))

        // 6. Undo last set -> restores set 1 weight/reps and clears logged set
        _ = WorkoutSessionReducer.reduce(state: &state, action: .undoLastSet, now: tLog.addingTimeInterval(25))
        #expect(state.activeSession?.strength?.loggedSets.isEmpty == true)
        #expect(state.activeSession?.strength?.currentSetIndex == 0)
        #expect(state.activeSession?.strength?.pendingWeightKg == 82.5)
        #expect(state.activeSession?.strength?.pendingReps == 9)

        // 7. Log set 1 again, rest expires automatically
        let tLog2 = tLog.addingTimeInterval(40)
        _ = WorkoutSessionReducer.reduce(state: &state, action: .logSet, now: tLog2)
        _ = WorkoutSessionReducer.reduce(state: &state, action: .restTimerExpired, now: tLog2.addingTimeInterval(91))
        #expect(state.activeSession?.strength?.phase == .ready)

        // 8. Finish workout -> disconnects sensor, ends Live Activity, queues Hevy upload
        let finishEffects = WorkoutSessionReducer.reduce(state: &state, action: .finishWorkout, now: tLog2.addingTimeInterval(120))
        #expect(finishEffects.contains(.disconnectSensor))
        #expect(finishEffects.contains(.endLiveActivity))
        #expect(finishEffects.contains(.clearActiveSession))
        #expect(state.summaryRecord?.loggedSets.count == 1)
        #expect(state.summaryRecord?.syncState == .pending)
    }

    @Test("Cardio pause/resume tracks active elapsed time accurately and supports target duration")
    func cardioPauseResumeAndTarget() {
        let t0 = Date(timeIntervalSince1970: 20_000)
        var state: WorkoutSessionState = .idle

        _ = WorkoutSessionReducer.reduce(state: &state, action: .start(.run(targetDurationSeconds: 1800)), now: t0)
        #expect(state.activeSession?.kind == .run)
        #expect(state.activeSession?.cardio?.targetDurationSeconds == 1800)

        // Run for 60s, then pause
        _ = WorkoutSessionReducer.reduce(state: &state, action: .pauseCardio, now: t0.addingTimeInterval(60))
        #expect(state.activeSession?.cardio?.phase.isPaused == true)
        #expect(state.activeSession?.cardio?.elapsedSeconds(at: t0.addingTimeInterval(120)) == 60)

        // Resume at t0+120, run another 30s -> total active elapsed should be 90s
        _ = WorkoutSessionReducer.reduce(state: &state, action: .resumeCardio, now: t0.addingTimeInterval(120))
        #expect(state.activeSession?.cardio?.elapsedSeconds(at: t0.addingTimeInterval(150)) == 90)
        #expect(state.activeSession?.cardio?.remainingSeconds(at: t0.addingTimeInterval(150)) == 1710)

        // Finish cardio -> does NOT enqueue Hevy upload
        let finishEffects = WorkoutSessionReducer.reduce(state: &state, action: .finishWorkout, now: t0.addingTimeInterval(150))
        #expect(state.summaryRecord?.activeDurationSeconds == 90)
        #expect(state.summaryRecord?.syncState == .notApplicable)
        #expect(!finishEffects.contains { if case .enqueueHevyUpload = $0 { return true }; return false })
    }

    @Test("Restoring active session after app termination resolves expired rest timer cleanly")
    func restoreSessionResolvesExpiredRest() {
        let t0 = Date(timeIntervalSince1970: 30_000)
        var state: WorkoutSessionState = .idle
        _ = WorkoutSessionReducer.reduce(state: &state, action: .start(.hevyRoutine(sampleRoutine())), now: t0)
        _ = WorkoutSessionReducer.reduce(state: &state, action: .logSet, now: t0.addingTimeInterval(10))

        guard let saved = state.activeSession else {
            Issue.record("Expected active session")
            return
        }

        var recoveredState: WorkoutSessionState = .idle
        let effects = WorkoutSessionReducer.reduce(
            state: &recoveredState,
            action: .restoreSession(saved),
            now: t0.addingTimeInterval(200)
        )
        #expect(recoveredState.activeSession?.strength?.phase == .ready)
        #expect(effects.contains(.connectSensor))
        #expect(effects.contains(.startLiveActivity))
    }

    @Test("Configurable HR zones classify accurately with custom thresholds")
    func configurableHeartRateZones() {
        let config = HeartRateZoneConfiguration(
            maxHeartRate: 200,
            warmUpMinRatio: 0.50,
            fatBurnMinRatio: 0.65,
            cardioMinRatio: 0.75,
            peakMinRatio: 0.85,
            maximumMinRatio: 0.92
        )
        #expect(HeartRateZone.classify(bpm: 120, configuration: config) == .warmUp)
        #expect(HeartRateZone.classify(bpm: 132, configuration: config) == .fatBurn)
        #expect(HeartRateZone.classify(bpm: 152, configuration: config) == .cardio)
        #expect(HeartRateZone.classify(bpm: 175, configuration: config) == .peak)
        #expect(HeartRateZone.classify(bpm: 190, configuration: config) == .maximum)
    }

    @Test("Completed strength workout maps cleanly to Hevy POST /v1/workouts payload")
    func hevyPostWorkoutMapping() {
        let t0 = Date(timeIntervalSince1970: 40_000)
        let record = CompletedWorkoutRecord(
            id: UUID(),
            kind: .strength,
            title: "Push Day",
            startedAt: t0,
            endedAt: t0.addingTimeInterval(2400),
            activeDurationSeconds: 2400,
            averageBPM: 134,
            maxBPM: 162,
            minBPM: 96,
            exercises: sampleRoutine().exercises,
            loggedSets: [
                LoggedSet(exerciseIndex: 0, exerciseTemplateID: "BENCH-1", exerciseTitle: "Bench Press", setIndex: 0, type: .normal, weightKg: 80, reps: 8),
                LoggedSet(exerciseIndex: 0, exerciseTemplateID: "BENCH-1", exerciseTitle: "Bench Press", setIndex: 1, type: .normal, weightKg: 82.5, reps: 8),
                LoggedSet(exerciseIndex: 1, exerciseTemplateID: "OHP-1", exerciseTitle: "Overhead Press", setIndex: 0, type: .normal, weightKg: 50, reps: 10)
            ],
            totalVolumeKg: 1800,
            syncState: .pending
        )

        let payload = record.toHevyPostRequest()
        #expect(payload.workout.title == "Push Day")
        #expect(payload.workout.exercises.count == 2)
        #expect(payload.workout.exercises[0].exerciseTemplateID == "BENCH-1")
        #expect(payload.workout.exercises[0].sets.count == 2)
        #expect(payload.workout.exercises[0].sets[1].weightKg == 82.5)
        #expect(payload.workout.exercises[1].exerciseTemplateID == "OHP-1")
        #expect(payload.workout.exercises[1].sets.count == 1)
    }
}

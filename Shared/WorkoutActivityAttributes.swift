import ActivityKit
import Foundation

/// ActivityKit attributes shared between the Atoll app and Widget Extension
/// for both interactive Strength workouts and Run/Cardio sessions.
public struct WorkoutActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        // Live HR telemetry
        public var bpm: Int
        public var minBPM: Int
        public var maxBPM: Int
        public var averageBPM: Int
        public var zone: HeartRateZone
        public var connectionState: LiveConnectionState
        public var batteryLevel: Int?
        public var sensorContactDetected: Bool

        // Strength state
        public var exerciseTitle: String?
        public var exerciseIndex: Int
        public var exerciseCount: Int
        public var setNumber: Int
        public var totalSets: Int
        public var weightKg: Double
        public var reps: Int
        public var previousText: String?
        public var isResting: Bool
        public var restStartedAt: Date?
        public var restEndsAt: Date?
        public var isAllSetsCompleted: Bool
        public var canUndo: Bool
        public var hasNextExercise: Bool

        // Optional for activities still running when the application is updated.
        // Only send display values. Never put notes or voice transcripts on the lock screen.
        public var workoutTitle: String?
        public var latestText: String?
        public var pendingLoadText: String?
        public var pendingKind: LoadKind?
        public var hasLoad: Bool?
        public var needsDetails: Bool?
        public var voiceLabel: String?
        public var voiceEnabled: Bool?
        public var actionKey: String?
        public var controlFailed: Bool?

        // Cardio / Run state
        public var isPaused: Bool
        public var elapsedStartDate: Date
        public var pausedElapsedSeconds: Int

        // Throttler signature
        public var stateSignature: String
        public var lastUpdated: Date

        public init(
            bpm: Int = 0,
            minBPM: Int = 0,
            maxBPM: Int = 0,
            averageBPM: Int = 0,
            zone: HeartRateZone = .resting,
            connectionState: LiveConnectionState = .disconnected,
            batteryLevel: Int? = nil,
            sensorContactDetected: Bool = true,
            exerciseTitle: String? = nil,
            exerciseIndex: Int = 0,
            exerciseCount: Int = 0,
            setNumber: Int = 0,
            totalSets: Int = 0,
            weightKg: Double = 0,
            reps: Int = 0,
            previousText: String? = nil,
            isResting: Bool = false,
            restStartedAt: Date? = nil,
            restEndsAt: Date? = nil,
            isAllSetsCompleted: Bool = false,
            canUndo: Bool = false,
            hasNextExercise: Bool = false,
            isPaused: Bool = false,
            elapsedStartDate: Date = Date(),
            pausedElapsedSeconds: Int = 0,
            stateSignature: String = "",
            lastUpdated: Date = Date()
        ) {
            self.bpm = bpm
            self.minBPM = minBPM
            self.maxBPM = maxBPM
            self.averageBPM = averageBPM
            self.zone = zone
            self.connectionState = connectionState
            self.batteryLevel = batteryLevel
            self.sensorContactDetected = sensorContactDetected
            self.exerciseTitle = exerciseTitle
            self.exerciseIndex = exerciseIndex
            self.exerciseCount = exerciseCount
            self.setNumber = setNumber
            self.totalSets = totalSets
            self.weightKg = weightKg
            self.reps = reps
            self.previousText = previousText
            self.isResting = isResting
            self.restStartedAt = restStartedAt
            self.restEndsAt = restEndsAt
            self.isAllSetsCompleted = isAllSetsCompleted
            self.canUndo = canUndo
            self.hasNextExercise = hasNextExercise
            self.isPaused = isPaused
            self.elapsedStartDate = elapsedStartDate
            self.pausedElapsedSeconds = pausedElapsedSeconds
            self.stateSignature = stateSignature
            self.lastUpdated = lastUpdated
        }

        public var formattedBPM: String {
            bpm > 0 && connectionState == .connected && sensorContactDetected ? "\(bpm)" : "—"
        }

        public var progress: String? {
            guard exerciseTitle != nil, setNumber > 0 else { return nil }
            return totalSets > 0 ? "\(setNumber)/\(totalSets)" : "\(setNumber)"
        }

        public var canLog: Bool {
            guard exerciseTitle != nil, !isAllSetsCompleted, needsDetails != true,
                  hasLoad == true, (1...1000).contains(reps) else { return false }
            if pendingKind == .bodyweight { return weightKg == 0 }
            return weightKg > 0 || totalSets > 0 || pendingKind == .total
        }

        public var restInterval: ClosedRange<Date>? {
            guard isResting, let start = restStartedAt, let end = restEndsAt, start < end else { return nil }
            return start...end
        }

        /// iOS can re-render stale content even when the app is suspended.
        public var activityContent: ActivityContent<Self> {
            ActivityContent(state: self, staleDate: restInterval?.upperBound, relevanceScore: 1)
        }

        public var formattedPausedElapsed: String {
            let mins = pausedElapsedSeconds / 60
            let secs = pausedElapsedSeconds % 60
            return String(format: "%d:%02d", mins, secs)
        }

        public static func from(
            session: ActiveWorkoutSession,
            preferences: WorkoutPreferences,
            now: Date = Date()
        ) -> ContentState {
            let strength = session.strength
            let cardio = session.cardio
            let isResting: Bool
            let restStart: Date?
            let restEnd: Date?
            let allDone: Bool

            if let s = strength {
                switch s.phase {
                case .ready:
                    isResting = false
                    restStart = nil
                    restEnd = nil
                    allDone = false
                case .resting(let startedAt, let endsAt):
                    isResting = endsAt > now
                    restStart = startedAt
                    restEnd = endsAt
                    allDone = false
                case .completedAllExercises:
                    isResting = false
                    restStart = nil
                    restEnd = nil
                    allDone = true
                }
            } else {
                isResting = false
                restStart = nil
                restEnd = nil
                allDone = false
            }

            let elapsedStart = cardio?.effectiveTimerStartDate(at: now) ?? session.startedAt
            let pausedSecs = Int((cardio?.elapsedSeconds(at: now) ?? 0).rounded())

            let fresh = session.lastHRSampleAt.map { now.timeIntervalSince($0) < 12 } ?? false
            let last = strength?.lastHere
            let latest = isResting ? strength?.loggedSets.last : last
            var state = ContentState(
                bpm: fresh ? session.hrCurrentBPM : 0,
                minBPM: session.hrMinBPM,
                maxBPM: session.hrMaxBPM,
                averageBPM: session.hrAverageBPM,
                zone: session.hrZone,
                connectionState: session.hrConnectionState,
                batteryLevel: session.batteryLevel,
                sensorContactDetected: session.sensorContactDetected,
                exerciseTitle: strength?.currentExercise.map { String($0.title.unicodeScalars.prefix(80)) },
                exerciseIndex: strength?.currentExerciseIndex ?? 0,
                exerciseCount: strength?.exercises.count ?? 0,
                setNumber: strength?.currentSetDisplayNumber ?? 0,
                totalSets: strength?.totalPlannedSetsInCurrentExercise ?? 0,
                weightKg: strength?.pendingWeightKg ?? 0,
                reps: strength?.pendingReps ?? 0,
                previousText: strength?.previousForCurrentSet?.formatted(unit: preferences.weightUnit),
                isResting: isResting,
                restStartedAt: restStart,
                restEndsAt: restEnd,
                isAllSetsCompleted: allDone,
                canUndo: latest != nil && latest?.id == strength?.loggedSets.last?.id,
                hasNextExercise: strength?.hasMoreExercises ?? false,
                isPaused: cardio?.phase.isPaused ?? false,
                elapsedStartDate: elapsedStart,
                pausedElapsedSeconds: pausedSecs,
                stateSignature: session.liveActivityStateSignature,
                lastUpdated: now
            )
            state.workoutTitle = String(session.title.unicodeScalars.prefix(80))
            state.actionKey = session.liveControlKey
            if let s = strength, let exercise = s.currentExercise {
                let unit = preferences.weightUnit
                let kind = s.pendingKind ?? exercise.loadKind
                state.pendingKind = kind
                state.hasLoad = s.hasPendingLoad == true || !exercise.sets.isEmpty || kind == .bodyweight
                state.pendingLoadText = kind?.load(s.pendingWeightKg, unit: unit)
                    ?? unit.formatWeight(kg: s.pendingWeightKg)
                // A plain repeat would discard the side, duration or distance.
                state.needsDetails = exercise.sets.isEmpty &&
                    (last?.side != nil || last?.seconds != nil || last?.metres != nil)
                if let latest {
                    var text = latest.display(unit: unit)
                    if latest.exerciseIndex != s.currentExerciseIndex {
                        text = "\(latest.exerciseTitle) · \(text)"
                    } else if latest.method == .unilateral, let group = latest.groupID,
                              let other = s.loggedSets.last(where: { $0.groupID == group && $0.id != latest.id }) {
                        if other.weightKg == latest.weightKg, other.loadKind == latest.loadKind,
                           let side = other.side, let otherSide = latest.side {
                            let load = latest.loadKind?.load(latest.weightKg, unit: unit)
                                ?? unit.formatWeight(kg: latest.weightKg)
                            text = "\(load) · \(side == .left ? "L" : "R") \(other.reps)  \(otherSide == .left ? "L" : "R") \(latest.reps)"
                        } else {
                            text = "\(other.display(unit: unit)) · \(text)"
                        }
                    }
                    state.latestText = String(text.unicodeScalars.prefix(120))
                }
            }
            return state
        }
    }

    public let workoutID: UUID
    public let kind: WorkoutKind
    public let title: String
    public let deviceName: String
    public let sessionStartDate: Date
    public let maxHeartRate: Int
    public let weightUnit: WeightUnit
    public let weightStepKg: Double
    public let targetDurationSeconds: Int?

    public init(
        workoutID: UUID,
        kind: WorkoutKind,
        title: String,
        deviceName: String,
        sessionStartDate: Date,
        maxHeartRate: Int,
        weightUnit: WeightUnit = .kg,
        weightStepKg: Double = 2.5,
        targetDurationSeconds: Int? = nil
    ) {
        self.workoutID = workoutID
        self.kind = kind
        self.title = title
        self.deviceName = deviceName
        self.sessionStartDate = sessionStartDate
        self.maxHeartRate = maxHeartRate
        self.weightUnit = weightUnit
        self.weightStepKg = weightStepKg
        self.targetDurationSeconds = targetDurationSeconds
    }
}

extension ActiveWorkoutSession {
    /// A control is valid only for the exact committed state which rendered it.
    /// Telemetry does not advance the revision, but any workout write consumes it.
    var liveControlKey: String {
        id.uuidString + "/" + (revision?.uuidString ?? "initial")
    }
}

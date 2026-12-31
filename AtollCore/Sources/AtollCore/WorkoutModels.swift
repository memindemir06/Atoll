import Foundation

/// High-level workout modality supported by Atoll.
public enum WorkoutKind: String, Codable, CaseIterable, Hashable, Sendable {
    case strength
    case run
    case cardio

    public var displayName: String {
        switch self {
        case .strength: return "Strength"
        case .run: return "Run"
        case .cardio: return "Cardio"
        }
    }

    public var symbolName: String {
        switch self {
        case .strength: return "dumbbell.fill"
        case .run: return "figure.run"
        case .cardio: return "heart.circle.fill"
        }
    }

    public var isCardioLike: Bool {
        self == .run || self == .cardio
    }
}

/// Weight unit preference for display and adjustments (stored internally in kg for Hevy API parity).
public enum WeightUnit: String, Codable, CaseIterable, Hashable, Sendable {
    case kg
    case lb

    public var symbol: String { rawValue }

    public static let lbPerKg: Double = 2.20462262185

    public func fromKg(_ kg: Double) -> Double {
        switch self {
        case .kg: return kg
        case .lb: return kg * Self.lbPerKg
        }
    }

    public func toKg(_ value: Double) -> Double {
        switch self {
        case .kg: return value
        case .lb: return value / Self.lbPerKg
        }
    }

    public func formatWeight(kg: Double) -> String {
        "\(formatCompactNumber(kg: kg)) \(symbol)"
    }

    public func formatCompactNumber(kg: Double) -> String {
        // Fractional gym plates often come in 1.25 kg increments.
        fromKg(kg).formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }
}

/// Set classification matching Hevy v1 API enum values.
public enum SetType: String, Codable, Hashable, Sendable {
    case warmup
    case normal
    case failure
    case dropset
}

/// Previous performance reference for a specific set (fetched from Hevy history or routine template).
public struct PreviousSetPerformance: Codable, Hashable, Sendable {
    public var weightKg: Double?
    public var reps: Int?

    public init(weightKg: Double? = nil, reps: Int? = nil) {
        self.weightKg = weightKg
        self.reps = reps
    }

    public func formatted(unit: WeightUnit) -> String? {
        switch (weightKg, reps) {
        case let (w?, r?):
            return "\(unit.formatCompactNumber(kg: w))\(unit.symbol)×\(r)"
        case let (nil, r?):
            return "\(r) reps"
        case let (w?, nil):
            return unit.formatWeight(kg: w)
        case (nil, nil):
            return nil
        }
    }
}

/// A planned set inside a strength exercise.
public struct PlannedSet: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var setNumber: Int
    public var type: SetType
    public var targetWeightKg: Double
    public var targetReps: Int
    public var previous: PreviousSetPerformance?

    public init(
        id: UUID = UUID(),
        setNumber: Int,
        type: SetType = .normal,
        targetWeightKg: Double = 0,
        targetReps: Int = 8,
        previous: PreviousSetPerformance? = nil
    ) {
        self.id = id
        self.setNumber = setNumber
        self.type = type
        self.targetWeightKg = max(0, targetWeightKg)
        self.targetReps = max(0, targetReps)
        self.previous = previous
    }
}

/// A completed strength set persisted immediately upon logging.
public struct LoggedSet: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var exerciseIndex: Int
    public var exerciseTemplateID: String
    public var exerciseTitle: String
    public var setIndex: Int
    public var type: SetType
    public var weightKg: Double
    public var reps: Int
    public var completedAt: Date
    public var heartRateAtCompletion: Int?
    // Optional additions preserve existing Codable workout records.
    public var loadKind: LoadKind?
    public var partials: Int?
    public var assisted: Int?
    public var rir: Int?
    public var rpe: Double?
    public var side: Side?
    public var seconds: Int?
    public var metres: Double?
    public var note: String?
    public var groupID: UUID?
    public var method: SetMethod?
    public var restUntil: Date?
    public var fullReps: Int { max(0, reps - (partials ?? 0) - (assisted ?? 0)) }

    public init(
        id: UUID = UUID(),
        exerciseIndex: Int,
        exerciseTemplateID: String,
        exerciseTitle: String,
        setIndex: Int,
        type: SetType = .normal,
        weightKg: Double,
        reps: Int,
        completedAt: Date = Date(),
        heartRateAtCompletion: Int? = nil
    ) {
        self.id = id
        self.exerciseIndex = exerciseIndex
        self.exerciseTemplateID = exerciseTemplateID
        self.exerciseTitle = exerciseTitle
        self.setIndex = setIndex
        self.type = type
        self.weightKg = max(0, weightKg)
        self.reps = max(0, reps)
        self.completedAt = completedAt
        self.heartRateAtCompletion = heartRateAtCompletion
    }
}

/// An exercise within a strength workout plan or Hevy routine.
public struct StrengthExercisePlan: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var exerciseTemplateID: String
    public var title: String
    public var restSeconds: Int
    /// A manual edit only applies to this occurrence. Cross-workout rules live in preferences.
    public var restOverrideSeconds: Int?
    public var notes: String?
    public var sets: [PlannedSet]
    public var loadKind: LoadKind?
    public var circuitID: UUID?
    public var circuitMethod: SetMethod?

    public init(
        id: UUID = UUID(),
        exerciseTemplateID: String,
        title: String,
        restSeconds: Int = 90,
        notes: String? = nil,
        sets: [PlannedSet]
    ) {
        self.id = id
        self.exerciseTemplateID = exerciseTemplateID
        self.title = title
        self.restSeconds = max(15, restSeconds)
        self.notes = notes
        self.sets = sets
    }
}

/// A Hevy or local strength workout routine.
public struct WorkoutRoutine: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var notes: String?
    public var updatedAt: Date?
    public var exercises: [StrengthExercisePlan]

    public init(
        id: String,
        title: String,
        notes: String? = nil,
        updatedAt: Date? = nil,
        exercises: [StrengthExercisePlan]
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.updatedAt = updatedAt
        self.exercises = exercises
    }

    public var totalSetCount: Int {
        exercises.reduce(0) { $0 + $1.sets.count }
    }
}

/// Cached Hevy exercise template metadata.
public struct ExerciseTemplate: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var primaryMuscleGroup: String?
    public var equipment: String?
    public var type: String?
    public var isCustom: Bool

    public init(
        id: String,
        title: String,
        primaryMuscleGroup: String? = nil,
        equipment: String? = nil,
        type: String? = nil,
        isCustom: Bool = false
    ) {
        self.id = id
        self.title = title
        self.primaryMuscleGroup = primaryMuscleGroup
        self.equipment = equipment
        self.type = type
        self.isCustom = isCustom
    }
}

/// Strength session sub-state driving automatic ready <-> resting transitions.
public enum StrengthSessionPhase: Codable, Hashable, Sendable {
    case ready
    case resting(startedAt: Date, endsAt: Date)
    case completedAllExercises

    public var isResting: Bool {
        if case .resting = self { return true }
        return false
    }

    public var restEndsAt: Date? {
        if case .resting(_, let endsAt) = self { return endsAt }
        return nil
    }
}

/// Complete deterministic state for an active strength session.
public struct StrengthSessionData: Codable, Hashable, Sendable {
    public var routineID: String?
    public var exercises: [StrengthExercisePlan]
    public var currentExerciseIndex: Int
    public var currentSetIndex: Int
    public var pendingWeightKg: Double
    public var pendingReps: Int
    public var loggedSets: [LoggedSet]
    public var pendingKind: LoadKind?
    public var skipNextRest: Bool?
    public var hasPendingLoad: Bool?
    public var phase: StrengthSessionPhase
    public var defaultRestSeconds: Int

    public init(
        routineID: String? = nil,
        exercises: [StrengthExercisePlan],
        currentExerciseIndex: Int = 0,
        currentSetIndex: Int = 0,
        pendingWeightKg: Double? = nil,
        pendingReps: Int? = nil,
        loggedSets: [LoggedSet] = [],
        phase: StrengthSessionPhase = .ready,
        defaultRestSeconds: Int = 90
    ) {
        self.routineID = routineID
        self.exercises = exercises
        self.currentExerciseIndex = currentExerciseIndex
        self.currentSetIndex = currentSetIndex
        let firstSet = exercises.indices.contains(currentExerciseIndex)
            ? exercises[currentExerciseIndex].sets.first
            : nil
        self.pendingWeightKg = pendingWeightKg ?? firstSet?.targetWeightKg ?? 20.0
        self.pendingReps = pendingReps ?? firstSet?.targetReps ?? 8
        self.loggedSets = loggedSets
        self.phase = phase
        self.defaultRestSeconds = max(15, defaultRestSeconds)
    }

    public var currentExercise: StrengthExercisePlan? {
        guard exercises.indices.contains(currentExerciseIndex) else { return nil }
        return exercises[currentExerciseIndex]
    }

    public var currentPlannedSet: PlannedSet? {
        guard let exercise = currentExercise, exercise.sets.indices.contains(currentSetIndex) else {
            return nil
        }
        return exercise.sets[currentSetIndex]
    }

    public var totalPlannedSetsInCurrentExercise: Int {
        currentExercise?.sets.count ?? 0
    }

    public var currentSetDisplayNumber: Int {
        guard totalPlannedSetsInCurrentExercise > 0 else { return currentExercise == nil ? 0 : currentSetIndex + 1 }
        return min(currentSetIndex + 1, totalPlannedSetsInCurrentExercise)
    }

    public var previousForCurrentSet: PreviousSetPerformance? {
        currentPlannedSet?.previous
    }

    public var totalVolumeKg: Double {
        loggedSets.reduce(0) { $0 + $1.volumeKg }
    }

    public var hasMoreExercises: Bool {
        currentExerciseIndex + 1 < exercises.count
    }

    public var nextExerciseTitle: String? {
        let nextIdx = currentExerciseIndex + 1
        guard exercises.indices.contains(nextIdx) else { return nil }
        return exercises[nextIdx].title
    }
}

/// Cardio / Run sub-state supporting pause/resume.
public enum CardioSessionPhase: Codable, Hashable, Sendable {
    case running
    case paused(pausedAt: Date)

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

/// Complete deterministic state for an active run or cardio session.
public struct CardioSessionData: Codable, Hashable, Sendable {
    public var phase: CardioSessionPhase
    public var accumulatedActiveSeconds: TimeInterval
    public var lastResumedAt: Date
    public var targetDurationSeconds: Int?

    public init(
        phase: CardioSessionPhase = .running,
        accumulatedActiveSeconds: TimeInterval = 0,
        lastResumedAt: Date = Date(),
        targetDurationSeconds: Int? = nil
    ) {
        self.phase = phase
        self.accumulatedActiveSeconds = max(0, accumulatedActiveSeconds)
        self.lastResumedAt = lastResumedAt
        self.targetDurationSeconds = targetDurationSeconds.flatMap { $0 > 0 ? $0 : nil }
    }

    public func elapsedSeconds(at now: Date) -> TimeInterval {
        switch phase {
        case .running:
            return max(0, accumulatedActiveSeconds + now.timeIntervalSince(lastResumedAt))
        case .paused:
            return max(0, accumulatedActiveSeconds)
        }
    }

    public func remainingSeconds(at now: Date) -> TimeInterval? {
        guard let target = targetDurationSeconds else { return nil }
        return max(0, TimeInterval(target) - elapsedSeconds(at: now))
    }

    /// Reference start date such that `now - effectiveTimerStartDate == elapsedSeconds`.
    /// Used by SwiftUI `Text(date, style: .timer)` in Live Activities when running.
    public func effectiveTimerStartDate(at now: Date) -> Date {
        now.addingTimeInterval(-elapsedSeconds(at: now))
    }
}

/// Single active workout session state.
public struct ActiveWorkoutSession: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: WorkoutKind
    public var title: String
    public var notes: String?
    public var startedAt: Date
    public var strength: StrengthSessionData?
    public var cardio: CardioSessionData?

    // Live HR telemetry embedded into the deterministic session state
    public var hrCurrentBPM: Int
    public var hrMinBPM: Int
    public var hrMaxBPM: Int
    public var hrAverageBPM: Int
    public var hrSampleCount: Int
    public var hrSumBPM: Int
    public var hrZone: HeartRateZone
    public var hrConnectionState: LiveConnectionState
    public var sensorContactDetected: Bool
    public var batteryLevel: Int?
    public var lastHRSampleAt: Date?
    public var revision: UUID?
    public var undoHistory: [StrengthSessionData]?
    struct UndoInfo: Codable, Hashable, Sendable {
        let title: String
        let notes: String?
    }
    var undoInfo: [UndoInfo]?

    func recentBPM(at now: Date) -> Int? {
        guard hrConnectionState == .connected, sensorContactDetected, hrCurrentBPM > 0,
              let sample = lastHRSampleAt, (0..<12).contains(now.timeIntervalSince(sample)) else { return nil }
        return hrCurrentBPM
    }

    public init(
        id: UUID = UUID(),
        kind: WorkoutKind,
        title: String,
        startedAt: Date = Date(),
        strength: StrengthSessionData? = nil,
        cardio: CardioSessionData? = nil,
        hrCurrentBPM: Int = 0,
        hrMinBPM: Int = 0,
        hrMaxBPM: Int = 0,
        hrAverageBPM: Int = 0,
        hrSampleCount: Int = 0,
        hrSumBPM: Int = 0,
        hrZone: HeartRateZone = .resting,
        hrConnectionState: LiveConnectionState = .disconnected,
        sensorContactDetected: Bool = true,
        batteryLevel: Int? = nil,
        lastHRSampleAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.strength = strength
        self.cardio = cardio
        self.hrCurrentBPM = hrCurrentBPM
        self.hrMinBPM = hrMinBPM
        self.hrMaxBPM = hrMaxBPM
        self.hrAverageBPM = hrAverageBPM
        self.hrSampleCount = hrSampleCount
        self.hrSumBPM = hrSumBPM
        self.hrZone = hrZone
        self.hrConnectionState = hrConnectionState
        self.sensorContactDetected = sensorContactDetected
        self.batteryLevel = batteryLevel
        self.lastHRSampleAt = lastHRSampleAt
    }

    public func activeDurationSeconds(at now: Date) -> TimeInterval {
        if let cardio {
            return cardio.elapsedSeconds(at: now)
        }
        return max(0, now.timeIntervalSince(startedAt))
    }

    /// Signature capturing non-BPM workout fields so LiveActivityThrottler pushes immediately on any change.
    public var liveActivityStateSignature: String {
        if let s = strength {
            let phaseKey: String
            switch s.phase {
            case .ready: phaseKey = "ready"
            case .resting(_, let end): phaseKey = "rest:\(Int(end.timeIntervalSince1970))"
            case .completedAllExercises: phaseKey = "done"
            }
            return "S:\(s.currentExerciseIndex):\(s.currentSetIndex):\(s.pendingWeightKg):\(s.pendingReps):\(s.loggedSets.count):\(phaseKey)"
        }
        if let c = cardio {
            let phaseKey = c.phase.isPaused ? "paused:\(Int(c.accumulatedActiveSeconds))" : "run:\(Int(c.lastResumedAt.timeIntervalSince1970))"
            return "C:\(phaseKey):\(c.targetDurationSeconds ?? 0)"
        }
        return "U"
    }
}

/// Idempotent Hevy sync lifecycle for completed strength workouts.
public enum HevySyncState: Codable, Hashable, Sendable {
    case notApplicable
    case pending
    case uploading
    case synced(hevyWorkoutID: String, syncedAt: Date)
    case failed(reason: String, attempts: Int)

    public var isSynced: Bool {
        if case .synced = self { return true }
        return false
    }

    public var needsUpload: Bool {
        switch self {
        case .pending, .failed:
            return true
        case .notApplicable, .uploading, .synced:
            return false
        }
    }
}

/// Durable completed workout record shown in the summary and retained for Hevy retry if unsynced.
public struct CompletedWorkoutRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: WorkoutKind
    public var title: String
    public var notes: String?
    public var startedAt: Date
    public var endedAt: Date
    public var activeDurationSeconds: TimeInterval
    public var averageBPM: Int
    public var maxBPM: Int
    public var minBPM: Int
    public var exercises: [StrengthExercisePlan]
    public var loggedSets: [LoggedSet]
    public var totalVolumeKg: Double
    public var syncState: HevySyncState

    public init(
        id: UUID,
        kind: WorkoutKind,
        title: String,
        startedAt: Date,
        endedAt: Date,
        activeDurationSeconds: TimeInterval,
        averageBPM: Int,
        maxBPM: Int,
        minBPM: Int,
        exercises: [StrengthExercisePlan] = [],
        loggedSets: [LoggedSet] = [],
        totalVolumeKg: Double = 0,
        syncState: HevySyncState = .notApplicable
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeDurationSeconds = max(0, activeDurationSeconds)
        self.averageBPM = averageBPM
        self.maxBPM = maxBPM
        self.minBPM = minBPM
        self.exercises = exercises
        self.loggedSets = loggedSets
        self.totalVolumeKg = totalVolumeKg
        self.syncState = syncState
    }
}

/// User-configurable workout preferences.
public struct WorkoutPreferences: Codable, Hashable, Sendable {
    public var weightUnit: WeightUnit
    public var weightIncrementKg: Double
    public var defaultRestSeconds: Int
    public var hrZones: HeartRateZoneConfiguration
    public var keepScreenAwake: Bool
    public var exerciseAliases: [String: String]?
    public var voiceID: String?
    public var requireWakePhrase: Bool?
    public var announceRest: Bool?
    public var quietMode: Bool?
    public var useLocalCoach: Bool?
    public var keepChat: Bool?
    public var coachingNotes: [CoachingNote]?
    public var exerciseRestSeconds: [String: Int]?
    public var heavyCompoundRestSeconds: Int?
    public var exerciseReminders: [String: String]?
    public var announcePRs: Bool?
    public var preferPhoneMic: Bool?
    public var monthlyLimitGBP: Int?
    public var autoVoice: Bool?
    public var showSpokenSummary: Bool?
    public var ttsEngine: String?
    public var phononVoice: String?
    public var sttEngine: String?
    public var useSileroVAD: Bool?
    public var coachProvider: String?
    public var coachModel: String?
    public var customCoachEndpoint: String?
    public var autoExtractMemories: Bool?
    public var earconsEnabled: Bool?
    public var speechRate: Double?
    public var openAITranscribeModel: String?
    public var naturalCoachReplies: Bool?
    public var tapToSpeak: Bool?

    public static let `default` = WorkoutPreferences()

    public init(
        weightUnit: WeightUnit = .kg,
        weightIncrementKg: Double = 2.5,
        defaultRestSeconds: Int = 90,
        hrZones: HeartRateZoneConfiguration = .default,
        keepScreenAwake: Bool = false
    ) {
        self.weightUnit = weightUnit
        self.weightIncrementKg = max(0.5, weightIncrementKg)
        self.defaultRestSeconds = max(15, defaultRestSeconds)
        self.hrZones = hrZones
        self.keepScreenAwake = keepScreenAwake
    }

    public var displayIncrement: Double {
        switch weightUnit {
        case .kg: return weightIncrementKg
        case .lb: return 5.0
        }
    }

    public var effectiveStepKg: Double {
        switch weightUnit {
        case .kg: return weightIncrementKg
        case .lb: return WeightUnit.lb.toKg(5.0)
        }
    }
}

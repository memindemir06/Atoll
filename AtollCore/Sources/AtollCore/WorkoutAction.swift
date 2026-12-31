import Foundation

/// Request payload to initialize a new workout session from idle.
public enum WorkoutStartRequest: Codable, Hashable, Sendable {
    case hevyRoutine(WorkoutRoutine)
    case quickStrength(title: String = "Strength", defaultRestSeconds: Int = 0)
    case run(title: String = "Run", targetDurationSeconds: Int? = nil)
    case cardio(title: String = "Cardio", targetDurationSeconds: Int? = nil)
}

/// Unified, serializable action enum driving the workout state machine.
/// Designed to be invoked identically by SwiftUI views, App Intents, LiveActivityIntents,
/// Control Centre controls, and future voice AI tool calls.
public enum WorkoutAction: Codable, Hashable, Sendable {
    // Lifecycle
    case start(WorkoutStartRequest)
    case finishWorkout
    case discardWorkout
    case dismissSummary
    case restoreSession(ActiveWorkoutSession)

    // Strength controls
    case adjustWeight(deltaKg: Double)
    case setWeight(weightKg: Double)
    case adjustReps(delta: Int)
    case setReps(reps: Int)
    case logSet
    case undoLastSet
    case extendRest(seconds: Int)
    case skipRest
    case nextExercise
    case previousExercise
    case skipExercise
    case addQuickExercise(
        templateID: String,
        title: String,
        targetSets: Int,
        weightKg: Double,
        reps: Int,
        restSeconds: Int
    )
    case restTimerExpired

    // Cardio / Run controls
    case pauseCardio
    case resumeCardio
    case toggleCardioPause

    // Sensor telemetry
    case heartRateUpdated(HeartRateMeasurement)
    case connectionStateChanged(LiveConnectionState)
    case batteryLevelUpdated(Int?)
    case sensorStaleDetected

    // Sync updates
    case markSyncState(workoutID: UUID, state: HevySyncState)
}

/// Deterministic side effects emitted by `WorkoutSessionReducer`.
/// Executed by the outer coordinator so the state machine itself remains 100% pure.
public enum WorkoutSideEffect: Equatable, Sendable {
    case connectSensor
    case disconnectSensor
    case startLiveActivity
    case updateLiveActivity(force: Bool)
    case endLiveActivity
    case persistActiveSession(ActiveWorkoutSession)
    case clearActiveSession
    case persistCompletedWorkout(CompletedWorkoutRecord)
    case enqueueHevyUpload(CompletedWorkoutRecord)
    case scheduleRestExpiry(endsAt: Date)
    case cancelRestExpiry
}

// MARK: - Clean Extension Points (Future Voice AI / Coaching / Analytics)

/// Compact, structured state summary suitable for future voice AI tool call responses.
public struct WorkoutToolSummary: Codable, Hashable, Sendable {
    public var stateKind: String
    public var workoutTitle: String?
    public var currentExercise: String?
    public var setProgress: String?
    public var weightKg: Double?
    public var reps: Int?
    public var isResting: Bool
    public var restEndsAt: Date?
    public var isPaused: Bool
    public var currentBPM: Int
    public var zone: String

    public init(
        stateKind: String,
        workoutTitle: String? = nil,
        currentExercise: String? = nil,
        setProgress: String? = nil,
        weightKg: Double? = nil,
        reps: Int? = nil,
        isResting: Bool = false,
        restEndsAt: Date? = nil,
        isPaused: Bool = false,
        currentBPM: Int = 0,
        zone: String = HeartRateZone.resting.title
    ) {
        self.stateKind = stateKind
        self.workoutTitle = workoutTitle
        self.currentExercise = currentExercise
        self.setProgress = setProgress
        self.weightKg = weightKg
        self.reps = reps
        self.isResting = isResting
        self.restEndsAt = restEndsAt
        self.isPaused = isPaused
        self.currentBPM = currentBPM
        self.zone = zone
    }
}

/// Protocol for executing any `WorkoutAction` from UI, App Intents, or future voice AI tools.
@MainActor
public protocol WorkoutActionExecutor: AnyObject {
    func dispatch(_ action: WorkoutAction) async -> WorkoutToolSummary
    func currentToolSummary() -> WorkoutToolSummary
}

/// Passive observer hook for future AI coaching, music integration, or running analytics.
public protocol WorkoutTelemetryObserver: AnyObject, Sendable {
    func didTransition(from previous: WorkoutSessionState, to next: WorkoutSessionState, via action: WorkoutAction)
}

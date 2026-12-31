import Foundation

public enum LoadKind: String, Codable, Hashable, CaseIterable, Sendable {
    case total, perDumbbell, perSide, added, assistance, stack, bodyweight
}

public enum Side: String, Codable, Hashable, Sendable {
    case left, right
}

public enum SetMethod: String, Codable, Hashable, Sendable {
    case drop, restPause, unilateral, superset, giant
}

public struct SetInput: Codable, Hashable, Sendable {
    public var weightKg: Double? = nil
    public var kind: LoadKind? = nil
    public var reps: Int? = nil // total including partials and assisted
    public var partials: Int? = nil
    public var assisted: Int? = nil
    public var type: SetType? = nil
    public var rir: Int? = nil
    public var rpe: Double? = nil
    public var side: Side? = nil
    public var seconds: Int? = nil
    public var metres: Double? = nil
    public var note: String? = nil
    public var moreReps: Int? = nil
    public var repeatLast = false
    public var skipRest = false
}

public enum CoachCommand: Codable, Hashable, Sendable {
    case start(title: String, exercise: String?)
    case select(String)
    case renameExercise(String)
    case renameWorkout(String)
    case workoutNote(String)
    case editExercise(id: UUID, title: String, notes: String?, restSeconds: Int)
    case deleteSet(UUID)
    case link(String, SetMethod)
    case set(SetInput)
    case group([SetInput], SetMethod)
    case correct(SetInput)
    case deleteLast, undo, history, progress, summary, heartRate
    case rest(seconds: Int, extend: Bool)
    case skipRest, noRest, restRemaining
    case finish, pauseVoice, stopSpeaking
    case note(String)
    case alias(String, String)
    case defaultRest(Int)
    case exerciseRest(seconds: Int, exercise: String?)
    case heavyCompoundRest(Int)
    case announcePRs(Bool), announceRest(Bool), quiet(Bool), unit(WeightUnit)
    case remember(CoachingNote.Category, String)
    case reminder(String)
    case memory, previousNotes
    case clarify(String)
}

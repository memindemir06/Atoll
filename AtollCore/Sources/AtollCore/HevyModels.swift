import Foundation

// MARK: - Hevy v1 API Response DTOs

public struct HevyRoutinesResponse: Codable, Sendable {
    public let page: Int
    public let pageCount: Int
    public let routines: [HevyRoutineDTO]

    enum CodingKeys: String, CodingKey {
        case page
        case pageCount = "page_count"
        case routines
    }
}

public struct HevyRoutineDTO: Codable, Sendable {
    public let id: String
    public let title: String
    public let notes: String?
    public let updatedAt: String?
    public let exercises: [HevyRoutineExerciseDTO]

    enum CodingKeys: String, CodingKey {
        case id, title, notes, exercises
        case updatedAt = "updated_at"
    }
}

public struct HevyRoutineExerciseDTO: Codable, Sendable {
    public let index: Int?
    public let title: String?
    public let exerciseTemplateID: String
    public let supersetID: Int?
    public let restSeconds: Int?
    public let notes: String?
    public let sets: [HevyRoutineSetDTO]

    enum CodingKeys: String, CodingKey {
        case index, title, notes, sets
        case exerciseTemplateID = "exercise_template_id"
        case supersetID = "superset_id"
        case restSeconds = "rest_seconds"
    }
}

public struct HevyRepRangeDTO: Codable, Sendable {
    public let start: Int?
    public let end: Int?
}

public struct HevyRoutineSetDTO: Codable, Sendable {
    public let index: Int?
    public let type: String?
    public let weightKg: Double?
    public let reps: Int?
    public let repRange: HevyRepRangeDTO?

    enum CodingKeys: String, CodingKey {
        case index, type, reps
        case weightKg = "weight_kg"
        case repRange = "rep_range"
    }
}

public struct HevyExerciseTemplatesResponse: Codable, Sendable {
    public let page: Int
    public let pageCount: Int
    public let exerciseTemplates: [HevyExerciseTemplateDTO]

    enum CodingKeys: String, CodingKey {
        case page
        case pageCount = "page_count"
        case exerciseTemplates = "exercise_templates"
    }
}

public struct HevyExerciseTemplateDTO: Codable, Sendable {
    public let id: String
    public let title: String
    public let type: String?
    public let primaryMuscleGroup: String?
    public let equipment: String?
    public let isCustom: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, type, equipment
        case primaryMuscleGroup = "primary_muscle_group"
        case isCustom = "is_custom"
    }

    public func toDomain() -> ExerciseTemplate {
        ExerciseTemplate(
            id: id,
            title: title,
            primaryMuscleGroup: primaryMuscleGroup,
            equipment: equipment,
            type: type,
            isCustom: isCustom ?? false
        )
    }
}

public struct HevyExerciseHistoryResponse: Codable, Sendable {
    public let exerciseHistory: [HevyExerciseHistoryEntryDTO]

    enum CodingKeys: String, CodingKey {
        case exerciseHistory = "exercise_history"
    }
}

public struct HevyExerciseHistoryEntryDTO: Codable, Sendable {
    public let workoutID: String?
    public let workoutTitle: String?
    public let workoutStartTime: String?
    public let weightKg: Double?
    public let reps: Int?
    public let setType: String?

    enum CodingKeys: String, CodingKey {
        case workoutID = "workout_id"
        case workoutTitle = "workout_title"
        case workoutStartTime = "workout_start_time"
        case weightKg = "weight_kg"
        case reps
        case setType = "set_type"
    }
}

// MARK: - Hevy v1 POST /v1/workouts Request & Response

public struct HevyPostWorkoutRequest: Codable, Equatable, Sendable {
    public let workout: HevyPostWorkoutBody

    public init(workout: HevyPostWorkoutBody) {
        self.workout = workout
    }
}

public struct HevyPostWorkoutBody: Codable, Equatable, Sendable {
    public let title: String
    public let description: String?
    public let startTime: String
    public let endTime: String
    public let isPrivate: Bool
    public let exercises: [HevyPostWorkoutExercise]

    enum CodingKeys: String, CodingKey {
        case title, description, exercises
        case startTime = "start_time"
        case endTime = "end_time"
        case isPrivate = "is_private"
    }

    public init(
        title: String,
        description: String?,
        startTime: String,
        endTime: String,
        isPrivate: Bool = false,
        exercises: [HevyPostWorkoutExercise]
    ) {
        self.title = title
        self.description = description
        self.startTime = startTime
        self.endTime = endTime
        self.isPrivate = isPrivate
        self.exercises = exercises
    }
}

public struct HevyPostWorkoutExercise: Codable, Equatable, Sendable {
    public let exerciseTemplateID: String
    public let supersetID: Int?
    public let restSeconds: Int?
    public let notes: String?
    public let sets: [HevyPostWorkoutSet]

    enum CodingKeys: String, CodingKey {
        case notes, sets
        case exerciseTemplateID = "exercise_template_id"
        case supersetID = "superset_id"
        case restSeconds = "rest_seconds"
    }

    public init(
        exerciseTemplateID: String,
        supersetID: Int? = nil,
        restSeconds: Int? = nil,
        notes: String? = nil,
        sets: [HevyPostWorkoutSet]
    ) {
        self.exerciseTemplateID = exerciseTemplateID
        self.supersetID = supersetID
        self.restSeconds = restSeconds
        self.notes = notes
        self.sets = sets
    }
}

public struct HevyPostWorkoutSet: Codable, Equatable, Sendable {
    public let type: String
    public let weightKg: Double?
    public let reps: Int?

    enum CodingKeys: String, CodingKey {
        case type, reps
        case weightKg = "weight_kg"
    }

    public init(type: String, weightKg: Double?, reps: Int?) {
        self.type = type
        self.weightKg = weightKg
        self.reps = reps
    }
}

public struct HevyPostWorkoutResponse: Codable, Sendable {
    public struct WorkoutIDWrapper: Codable, Sendable {
        public let id: String
    }

    public let workout: [WorkoutIDWrapper]?
    public let id: String?

    public var resolvedID: String {
        if let id, !id.isEmpty { return id }
        if let first = workout?.first?.id, !first.isEmpty { return first }
        return "hevy-uploaded"
    }
}

// MARK: - Domain Mapping Helpers

public extension HevyRoutineDTO {
    func toDomain(
        templatesByID: [String: ExerciseTemplate],
        previousByTemplateID: [String: [PreviousSetPerformance]],
        defaultRestSeconds: Int = 90
    ) -> WorkoutRoutine {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsedDate = updatedAt.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }

        let mappedExercises: [StrengthExercisePlan] = exercises.map { ex in
            let resolvedTitle = ex.title
                ?? templatesByID[ex.exerciseTemplateID]?.title
                ?? "Exercise"
            let historySets = previousByTemplateID[ex.exerciseTemplateID] ?? []

            let mappedSets: [PlannedSet] = ex.sets.enumerated().map { idx, setDTO in
                let prev = historySets.indices.contains(idx) ? historySets[idx] : nil
                let fallbackWeight = prev?.weightKg ?? 0
                let fallbackReps = prev?.reps ?? setDTO.repRange?.start ?? 8
                let resolvedType = SetType(rawValue: setDTO.type ?? "normal") ?? .normal
                return PlannedSet(
                    setNumber: idx + 1,
                    type: resolvedType,
                    targetWeightKg: setDTO.weightKg ?? fallbackWeight,
                    targetReps: setDTO.reps ?? fallbackReps,
                    previous: prev
                )
            }

            let safeSets = mappedSets.isEmpty
                ? [PlannedSet(setNumber: 1, targetWeightKg: historySets.first?.weightKg ?? 20, targetReps: historySets.first?.reps ?? 8, previous: historySets.first)]
                : mappedSets

            return StrengthExercisePlan(
                exerciseTemplateID: ex.exerciseTemplateID,
                title: resolvedTitle,
                restSeconds: ex.restSeconds ?? defaultRestSeconds,
                notes: ex.notes,
                sets: safeSets
            )
        }

        return WorkoutRoutine(
            id: id,
            title: title,
            notes: notes,
            updatedAt: parsedDate,
            exercises: mappedExercises
        )
    }
}

public extension CompletedWorkoutRecord {
    /// Builds a Hevy API v1 `POST /v1/workouts` payload grouping completed sets by exercise in order.
    func toHevyPostRequest() -> HevyPostWorkoutRequest {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        // Group logged sets preserving first-seen exercise order
        var orderedKeys: [Int] = []
        var grouped: [Int: [LoggedSet]] = [:]
        for set in loggedSets {
            if grouped[set.exerciseIndex] == nil {
                orderedKeys.append(set.exerciseIndex)
            }
            grouped[set.exerciseIndex, default: []].append(set)
        }

        let payloadExercises: [HevyPostWorkoutExercise] = orderedKeys.compactMap { exIdx in
            guard let sets = grouped[exIdx], !sets.isEmpty else { return nil }
            let first = sets[0]
            let plan = exercises.indices.contains(exIdx) ? exercises[exIdx] : nil
            let payloadSets = sets.map { s in
                HevyPostWorkoutSet(
                    type: s.type.rawValue,
                    weightKg: s.weightKg,
                    reps: s.reps
                )
            }
            return HevyPostWorkoutExercise(
                exerciseTemplateID: first.exerciseTemplateID,
                supersetID: nil,
                restSeconds: plan?.restSeconds,
                notes: plan?.notes,
                sets: payloadSets
            )
        }

        let hrSummary: String? = averageBPM > 0
            ? "Tracked with Atoll · Avg HR \(averageBPM) BPM · Max HR \(maxBPM) BPM · Session \(id.uuidString.prefix(8))"
            : "Tracked with Atoll · Session \(id.uuidString.prefix(8))"

        return HevyPostWorkoutRequest(
            workout: HevyPostWorkoutBody(
                title: title,
                description: hrSummary,
                startTime: iso.string(from: startedAt),
                endTime: iso.string(from: endedAt),
                isPrivate: false,
                exercises: payloadExercises
            )
        )
    }
}

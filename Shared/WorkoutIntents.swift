import AppIntents
import Foundation

// MARK: - Interactive Live Activity Intents (Lock Screen & Dynamic Island)

enum WorkoutControl: String, AppEnum {
    case lowerLoad, raiseLoad, lowerReps, raiseReps, log, undo, extend, skip, next
    case pause, resume, finish, pauseVoice

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Workout action"
    static let caseDisplayRepresentations: [WorkoutControl: DisplayRepresentation] = [
        .lowerLoad: "Decrease weight", .raiseLoad: "Increase weight",
        .lowerReps: "Decrease reps", .raiseReps: "Increase reps",
        .log: "Log set", .undo: "Undo last set", .extend: "Add 30 seconds",
        .skip: "Skip rest", .next: "Next exercise", .pause: "Pause",
        .resume: "Resume", .finish: "Finish workout", .pauseVoice: "Pause voice"
    ]
}

/// Keep button actions in the app process, including a launch from a locked phone.
/// A replay of the same archived button cannot mutate a newer workout revision.
struct WorkoutControlIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Update workout"
    static let isDiscoverable = false

    @Parameter(title: "Action") var control: WorkoutControl
    @Parameter(title: "Workout revision") var key: String

    init() {}

    init(_ control: WorkoutControl, state: WorkoutActivityAttributes.ContentState) {
        self.control = control
        self.key = state.actionKey ?? ""
    }

    func perform() async throws -> some IntentResult {
        await WorkoutActionDispatcher.shared.perform(control, key: key)
        return .result()
    }
}

// MARK: - App Shortcuts & Control Centre Launch Intents

public enum WorkoutLaunchModeAppEnum: String, AppEnum {
    case quickStrength
    case run
    case cardio

    public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Workout Type"

    public static var caseDisplayRepresentations: [WorkoutLaunchModeAppEnum: DisplayRepresentation] = [
        .quickStrength: DisplayRepresentation(title: "Quick Strength", image: .init(systemName: "dumbbell.fill")),
        .run: DisplayRepresentation(title: "Run", image: .init(systemName: "figure.run")),
        .cardio: DisplayRepresentation(title: "Cardio", image: .init(systemName: "heart.circle.fill"))
    ]
}

public struct StartWorkoutAppIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Workout"
    public static var description = IntentDescription("Opens Atoll and starts a strength, run, or cardio workout session.")
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "Workout Type", default: .quickStrength)
    public var mode: WorkoutLaunchModeAppEnum

    @Parameter(title: "Target Minutes")
    public var targetMinutes: Int?

    public init() {
        self.mode = .quickStrength
        self.targetMinutes = nil
    }

    public init(mode: WorkoutLaunchModeAppEnum, targetMinutes: Int? = nil) {
        self.mode = mode
        self.targetMinutes = targetMinutes
    }

    public func perform() async throws -> some IntentResult {
        let targetSecs = targetMinutes.map { min(1440, max(1, $0)) * 60 }
        let request: WorkoutStartRequest
        switch mode {
        case .quickStrength:
            request = .quickStrength()
        case .run:
            request = .run(targetDurationSeconds: targetSecs)
        case .cardio:
            request = .cardio(targetDurationSeconds: targetSecs)
        }
        _ = await WorkoutActionDispatcher.shared.dispatch(.start(request))
        return .result()
    }
}

public struct StartHevyRoutineAppIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Hevy Routine"
    public static var description = IntentDescription("Starts a cached Hevy strength routine in Atoll.")
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "Routine Name")
    public var routineName: String?

    public init() {
        self.routineName = nil
    }

    public init(routineName: String?) {
        self.routineName = routineName
    }

    public func perform() async throws -> some IntentResult {
        let routines = WorkoutPersistenceStore.shared.loadRoutines()
        let selected: WorkoutRoutine?
        if let query = routineName?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            selected = routines.first { $0.title.localizedCaseInsensitiveContains(query) } ?? routines.first
        } else {
            selected = routines.first
        }

        let request: WorkoutStartRequest = selected.map { .hevyRoutine($0) } ?? .quickStrength()
        _ = await WorkoutActionDispatcher.shared.dispatch(.start(request))
        return .result()
    }
}

public struct AtollAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartWorkoutAppIntent(mode: .quickStrength),
            phrases: [
                "Start a strength workout in \(.applicationName)",
                "Start lifting in \(.applicationName)"
            ],
            shortTitle: "Quick Strength",
            systemImageName: "dumbbell.fill"
        )
        AppShortcut(
            intent: StartHevyRoutineAppIntent(),
            phrases: [
                "Start my Hevy routine in \(.applicationName)",
                "Start routine in \(.applicationName)"
            ],
            shortTitle: "Start Routine",
            systemImageName: "list.bullet.clipboard.fill"
        )
        AppShortcut(
            intent: StartWorkoutAppIntent(mode: .run),
            phrases: [
                "Start a run in \(.applicationName)"
            ],
            shortTitle: "Start Run",
            systemImageName: "figure.run"
        )
        AppShortcut(
            intent: StartWorkoutAppIntent(mode: .cardio),
            phrases: [
                "Start cardio in \(.applicationName)"
            ],
            shortTitle: "Start Cardio",
            systemImageName: "heart.circle.fill"
        )
    }
}

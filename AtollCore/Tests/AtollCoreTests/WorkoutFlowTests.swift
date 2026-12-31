import Foundation
import Testing
@testable import AtollCore

/// Drive the same parser, typed commands and durable transaction that the coordinator uses.
/// A controlled clock keeps countdown checks independent of test execution speed.
private final class WorkoutFlow {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private(set) lazy var database = WorkoutDatabase(directory: directory)
    private(set) var state = WorkoutSessionState.idle
    private(set) var preferences = WorkoutPreferences.default
    private(set) var history: [CompletedWorkoutRecord] = []
    private(set) var now = Date(timeIntervalSince1970: 1_750_000_000)

    deinit { try? FileManager.default.removeItem(at: directory) }
    var strength: StrengthSessionData? { state.activeSession?.strength }
    var sets: [LoggedSet] { strength?.loggedSets ?? [] }

    @discardableResult
    func send(_ text: String, id: UUID = UUID(), awaitingExercise: Bool = false) throws -> WorkoutTransition {
        let command = try #require(WorkoutLanguage.parse(text, active: state.isActive, unit: preferences.weightUnit,
            currentExercise: strength?.currentExercise?.title, currentKind: strength?.pendingKind,
            awaitingExercise: awaitingExercise), "Unrecognised turn: \(text)")
        return try apply(.command(command), id: id)
    }

    @discardableResult
    func apply(_ operation: WorkoutOperation, id: UUID = UUID()) throws -> WorkoutTransition {
        now.addTimeInterval(1)
        let result = try database.execute(operation, id: id, state: state, preferences: preferences, history: history, now: now)
        state = result.state
        preferences = result.preferences
        if result.state.summaryRecord != nil { history = try database.completed() }
        return result
    }

    func reopen(after seconds: Double = 0) throws {
        now.addTimeInterval(seconds)
        database = WorkoutDatabase(directory: directory)
        preferences = try database.preferences()
        history = try database.completed()
        state = .idle
        if let active = try database.active() { try apply(.action(.restoreSession(active))) }
    }
}

@Suite("Directed turns through durable workout tools")
struct WorkoutFlowTests {
    @Test("Handoff workout survives retry, restart, finish and selection in a second workout")
    func spontaneousWorkout() throws {
        let flow = WorkoutFlow()
        let start = try flow.send("Back day, starting with pulldowns")
        #expect(start.effects.contains(.startLiveActivity) && start.effects.contains(.connectSensor))
        #expect(flow.state.activeSession?.title == "Back day")
        #expect(flow.strength?.currentExercise?.title == "Lat Pulldown")
        let id = UUID()
        try flow.send("70 for twelve", id: id)
        try flow.send("Same weight, ten")
        try flow.send("Actually, nine")
        #expect(flow.sets.map(\.reps) == [12, 9])
        try flow.send("Eight, last two partials")
        try flow.send("Drop to 40 and do another eight")
        let deadline = try #require(flow.strength?.phase.restEndsAt)
        try flow.send("Give me another thirty seconds")
        #expect(flow.strength?.phase.restEndsAt == deadline.addingTimeInterval(30))
        #expect(flow.sets.last?.restUntil == flow.strength?.phase.restEndsAt)
        try flow.send("Switch to cable rows")
        try flow.send("Twenty per side")
        #expect(flow.sets.count == 4)
        let linkedID = UUID()
        try flow.send("Left ten, right twelve", id: linkedID)
        let logged = flow.sets
        try #require(logged.count == 6)
        #expect(logged.map(\.weightKg) == [70, 70, 70, 40, 20, 20])
        #expect(logged.map(\.fullReps) == [12, 9, 6, 8, 10, 12])
        #expect(logged[2].partials == 2)
        #expect(logged[2].method == .drop && logged[3].method == .drop)
        #expect(logged[2].groupID != nil && logged[2].groupID == logged[3].groupID)
        #expect(logged[4].groupID != nil && logged[4].groupID == logged[5].groupID)
        #expect(logged[4].side == .left && logged[5].side == .right)
        #expect(logged[4].loadKind == .perSide && logged[5].loadKind == .perSide)
        #expect(logged[4].groupID != logged[2].groupID)
        #expect(logged.allSatisfy { $0.heartRateAtCompletion == nil })
        let before = flow.state.activeSession
        try flow.reopen(after: 15)
        #expect(flow.state.activeSession == before)
        #expect(try flow.send("Left ten, right twelve", id: linkedID).duplicate)
        #expect(try flow.send("70 for twelve", id: id).duplicate)
        #expect(flow.sets == logged)
        let finish = try flow.send("Finish workout")
        #expect(finish.effects.contains(.disconnectSensor) && finish.effects.contains(.endLiveActivity))
        #expect(finish.state.summaryRecord?.syncState == .notApplicable)
        try flow.reopen()
        #expect(flow.state == .idle)
        #expect(flow.history.first?.loggedSets == logged)
        let again = try flow.send("Back day, starting with pulldowns")
        #expect(again.reply?.contains("Last time") == true)
        #expect(flow.strength?.pendingWeightKg == 70)
        #expect(try flow.send("What did I do last time?").reply?.contains("40 kg") == true)
        try flow.send("Let's stay there but go slower.")
        try flow.send("Twelve.")
        #expect(flow.sets.map(\.weightKg) == [70])
        #expect(flow.strength?.currentExercise?.notes == "Let's stay there but go slower.")
    }

    @Test("Typed correction, manual editing, voice shorthand and undo share one session")
    func editing() throws {
        let flow = WorkoutFlow()
        try flow.send("Start a workout")
        try flow.send("Flat press", awaitingExercise: true)
        try flow.send("80 total for ten")
        try flow.send("I meant incline press, not flat press.")
        #expect(flow.sets.first?.exerciseTitle == "Incline Press")
        var updated = try #require(flow.sets.first)
        updated.weightKg = 75
        updated.reps = 8
        try flow.apply(.editSet(updated))
        try flow.send("Same again")
        try flow.send("Actually, nine")
        #expect(flow.sets.map(\.weightKg) == [75, 75])
        #expect(flow.sets.map(\.reps) == [8, 9])
        try flow.send("Undo that")
        #expect(flow.sets.map(\.reps) == [8, 8])
        try flow.apply(.command(.deleteSet(updated.id)))
        #expect(flow.sets.map(\.setIndex) == [0])
        try flow.send("Undo that")
        let exercise = try #require(flow.strength?.currentExercise)
        try flow.apply(.command(.editExercise(id: exercise.id, title: "Incline bench", notes: "Pause", restSeconds: 105)))
        #expect(flow.sets.allSatisfy { $0.exerciseTitle == "Incline bench" && $0.exerciseTemplateID == "local:incline bench" })
        try flow.send("Call this workout Push day")
        try flow.send("Workout note: Short session.")
        try flow.reopen()
        #expect(flow.state.activeSession?.notes == "Short session.")
        try flow.send("Undo")
        #expect(flow.state.activeSession?.notes == nil)
        #expect(flow.state.activeSession?.title == "Push Day")
        try flow.send("Workout note: Try a longer rest.")
        try flow.send("Finish workout")
        #expect(flow.history.first?.notes == "Try a longer rest.")
        #expect(flow.history.first?.totalVolumeKg == 1200)
    }

    @Test("Linked sets stay atomic, and a one-turn undo can reverse a drop without deleting its parent")
    func groupedUndo() throws {
        let flow = WorkoutFlow()
        try flow.send("Starting with pulldowns")
        try flow.send("70 for twelve")
        let original = flow.sets
        let deadline = flow.strength?.phase.restEndsAt
        try flow.send("Drop to 40 and do another eight")
        #expect(throws: CoachError.self) { try flow.send("Actually, 90 kilos") }
        #expect(flow.sets.last?.weightKg == 40)
        try flow.send("Undo that")
        #expect(flow.sets == original)
        #expect(flow.strength?.phase.restEndsAt == deadline)
        #expect(throws: CoachError.self) { try flow.send("Drop to 90 for eight") }
        #expect(flow.sets == original)
        try flow.send("Rest pause another four")
        #expect(flow.sets.map(\.method) == [.restPause, .restPause])
        try flow.send("Delete the last set")
        #expect(flow.sets.isEmpty)
        try flow.send("Undo")
        #expect(flow.sets.map(\.reps) == [12, 4])
        try flow.send("Left 20 per side for ten and right 25 per side for twelve")
        try flow.send("Left nine right ten")
        #expect(flow.sets.map(\.weightKg) == [70, 70, 20, 25, 20, 25])
        #expect(throws: CoachError.self) { try flow.send("Actually, nine") }
        try flow.send("Actually, left eight")
        #expect(flow.sets.map(\.reps) == [12, 4, 10, 12, 8, 10])
        try flow.apply(.action(.undoLastSet))
        #expect(flow.sets.map(\.reps) == [12, 4, 10, 12])
        let last = try #require(flow.sets.last)
        try flow.apply(.command(.deleteSet(last.id)))
        #expect(flow.sets.last?.groupID == nil)
        #expect(flow.sets.last?.side == .left)
    }

    @Test("Exercise rest overrides, aliases, reminders, memory and optional record cues survive relaunch")
    func preferences() throws {
        let flow = WorkoutFlow()
        try flow.send("I'm currently focusing on shoulders.")
        try flow.send("Remember that I need to avoid lunges.")
        try flow.send("When I say rows, I normally mean chest-supported rows.")
        try flow.send("I prefer three minutes of rest on heavy compounds.")
        try flow.send("Don't remind me about PRs every time.")
        try flow.send("Starting with bench")
        #expect(flow.strength?.currentExercise?.restSeconds == 180)
        try flow.send("Switch to rows")
        #expect(flow.strength?.currentExercise?.title == "Chest Supported Rows")
        try flow.send("Set rest for this exercise to two minutes.")
        try flow.send("Set default rest to one minute")
        try flow.send("Remind me next time to control the eccentric.")
        try flow.send("40 total for ten")
        #expect(flow.strength?.phase.restEndsAt == flow.now.addingTimeInterval(120))
        try flow.send("Finish workout")
        try flow.reopen()
        #expect(flow.preferences.announcePRs == false)
        #expect(flow.preferences.coachingNotes?.map(\.category) == [.goal, .constraint])
        #expect(try flow.send("What do you remember?").reply?.contains("shoulders") == true)
        let selection = try flow.send("Starting with rows")
        #expect(selection.reply?.contains("control the eccentric") == true)
        #expect(flow.preferences.exerciseReminders?.isEmpty == true)
        try flow.send("Announce PRs")
        let record = try flow.send("Two more than last time.")
        #expect(record.reply?.contains("Rep record") == true)
        #expect(flow.sets.last?.reps == 12)
        #expect(flow.sets.last?.loadKind == .total)
        #expect(flow.strength?.phase.restEndsAt == flow.now.addingTimeInterval(120))
        try flow.send("Quiet mode")
        #expect(try flow.send("Fourteen").reply == "Logged.")
        try flow.send("Switch to cable curls")
        #expect(flow.strength?.currentExercise?.restSeconds == 60)
        try flow.send("Switch to rows")
        #expect(flow.strength?.currentSetIndex == 2)
    }

    @Test("Lock Screen rest controls and expiry reconcile with the saved deadline")
    func restExpiry() throws {
        let flow = WorkoutFlow()
        try flow.send("Starting with planks")
        try flow.send("Held for a minute")
        let original = try #require(flow.strength?.phase.restEndsAt)
        try flow.apply(.action(.extendRest(seconds: 30)))
        #expect(flow.sets.last?.restUntil == original.addingTimeInterval(30))
        try flow.reopen(after: 95)
        #expect(flow.strength?.phase.isResting == true)
        try flow.apply(.action(.skipRest))
        #expect(flow.sets.last?.restUntil == nil && flow.strength?.phase == .ready)
        try flow.send("Same again")
        #expect(flow.sets.last?.seconds == 60)
        try flow.reopen(after: 110)
        #expect(flow.strength?.phase == .ready)
        try flow.send("Don't start a timer for this one.")
        try flow.send("10 kilos for 45 seconds")
        #expect(flow.strength?.phase == .ready)
        #expect(flow.sets.last?.weightKg == 10 && flow.sets.last?.seconds == 45)
        try flow.send("Switch to treadmill")
        try flow.send("Ran 2.5 km in twelve minutes")
        #expect(flow.sets.last?.metres == 2500 && flow.sets.last?.seconds == 720)
    }

    @Test("Only recent readings with usable contact count toward sets and summary")
    func heartRate() throws {
        let flow = WorkoutFlow()
        try flow.send("Starting with dips")
        try flow.apply(.action(.connectionStateChanged(.connected)))
        try flow.apply(.action(.heartRateUpdated(.init(bpm: 130, sensorContact: .detected, timestamp: flow.now))))
        try flow.send("Bodyweight for ten")
        #expect(flow.sets.last?.heartRateAtCompletion == 130)
        try flow.apply(.action(.heartRateUpdated(.init(bpm: 180, sensorContact: .notDetected, timestamp: flow.now))))
        try flow.send("Same again")
        #expect(flow.sets.last?.heartRateAtCompletion == nil)
        #expect(flow.state.activeSession?.hrCurrentBPM == 0)
        try flow.apply(.action(.heartRateUpdated(.init(bpm: 120, sensorContact: .notSupported, timestamp: flow.now))))
        try flow.apply(.action(.connectionStateChanged(.disconnected)))
        #expect(flow.state.activeSession?.hrCurrentBPM == 0)
        try flow.apply(.action(.connectionStateChanged(.connected)))
        try flow.apply(.action(.heartRateUpdated(.init(bpm: 125, sensorContact: .detected, timestamp: flow.now))))
        try flow.send("Same again")
        try flow.reopen()
        #expect(flow.state.activeSession?.hrCurrentBPM == 0)
        try flow.send("Same again")
        #expect(flow.sets.last?.heartRateAtCompletion == nil)
        try flow.send("Finish workout")
        #expect(flow.history.first?.averageBPM == 125)
        #expect(flow.history.first?.maxBPM == 130)
    }

    @Test("Cardio retains workout notes and rename history")
    func cardio() throws {
        let flow = WorkoutFlow()
        try flow.apply(.action(.start(.run())))
        try flow.send("Call this workout Easy run")
        try flow.send("Workout note: Outside.")
        try flow.send("Undo")
        #expect(flow.state.activeSession?.notes == nil)
        try flow.send("Workout note: Indoors.")
        try flow.send("Finish workout")
        #expect(flow.history.first?.title == "Easy Run")
        #expect(flow.history.first?.notes == "Indoors.")
    }
}

import Foundation
import SQLite3
import Testing
@testable import AtollCore

@Suite("Workout database and structured tools")
struct WorkoutDatabaseTests {
    @Test("Acknowledged no-ops cannot rewrite a newer preference. Opting out clears chat atomically")
    func noOpRetry() throws {
        try withStore { store, directory in
            let request = UUID()
            let rest = WorkoutOperation.command(.defaultRest(WorkoutPreferences.default.defaultRestSeconds))
            _ = try store.perform(rest, id: request)
            _ = try store.perform(.command(.defaultRest(180)))
            let reopened = WorkoutDatabase(directory: directory)
            #expect(try reopened.perform(rest, id: request).duplicate)
            #expect(try reopened.preferences().defaultRestSeconds == 180)
            var prefs = try reopened.preferences()
            prefs.keepChat = true
            try reopened.save(prefs)
            try reopened.saveTurns([CoachTurn(id: UUID(), sessionID: nil, question: "Hi", answer: "Hello", advisory: false)])
            prefs.keepChat = false
            try reopened.save(prefs)
            #expect(try store.turns().isEmpty)
        }
    }

    private let start = WorkoutOperation.command(.start(title: "Back", exercise: "Pulldowns"))
    private let log = WorkoutOperation.command(.set(SetInput(weightKg: 70, kind: .total, reps: 12)))
    private let finish = WorkoutOperation.command(.finish)

    private func withStore(_ body: (WorkoutDatabase, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(WorkoutDatabase(directory: directory), directory)
    }

    /// Fault the final receipt write after the session and preference writes have succeeded.
    /// The trigger lives only in this test's temporary store.
    private func setReceiptFailure(_ enabled: Bool, at directory: URL) throws {
        let file = directory.appendingPathComponent("training.sqlite")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let sql = enabled ? """
            CREATE TRIGGER fail_receipt BEFORE INSERT ON records WHEN NEW.key LIKE 'request:%'
            BEGIN SELECT RAISE(ABORT, 'Simulated receipt failure'); END
            """ : "DROP TRIGGER fail_receipt"
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    @Test("Failure at the last SQL write rolls back sets, preferences, finish and receipts")
    func atomicChanges() throws {
        try withStore { store, directory in
            let session = try store.perform(start).state
            let rest = WorkoutOperation.command(.defaultRest(180))
            let setID = UUID(), restID = UUID(), finishID = UUID()
            try setReceiptFailure(true, at: directory)
            for (operation, id) in [(log, setID), (rest, restID), (finish, finishID)] {
                #expect(throws: CoachError.self) { try store.perform(operation, from: session, id: id) }
                let reader = WorkoutDatabase(directory: directory)
                #expect(try reader.active() == session.activeSession)
                #expect(try reader.preferences() == .default)
                #expect(try reader.completed().isEmpty)
            }
            try setReceiptFailure(false, at: directory)
            let updated = try store.perform(rest, from: session, id: restID)
            #expect(try store.preferences().defaultRestSeconds == 180)
            let logged = try store.perform(log, from: updated.state, id: setID)
            #expect(logged.state.activeSession?.strength?.phase.restEndsAt == Date(timeIntervalSince1970: 1180))
            let finished = try store.perform(finish, from: logged.state, id: finishID)
            let saved = try #require(finished.state.summaryRecord)
            #expect(saved.loggedSets.count == 1)
            #expect(try store.completed() == [saved])
            #expect(try store.active() == nil)
        }
    }

    @Test("A second SQLite connection cannot overwrite a newer revision or resurrect a finished session")
    func staleWriter() throws {
        try withStore { app, directory in
            let session = try app.perform(start).state
            let widget = WorkoutDatabase(directory: directory)
            let old = try #require(try widget.active())
            let current = try app.perform(log, from: session).state
            let requestID = UUID()
            #expect(throws: CoachError.self) { try widget.perform(finish, from: .active(old), id: requestID) }
            #expect(throws: CoachError.self) { try widget.perform(.action(.restoreSession(old))) }
            #expect(throws: CoachError.self) { try widget.perform(start) }
            #expect(try app.active() == current.activeSession)
            let latest = try #require(try widget.active())
            let completed = try widget.perform(finish, from: .active(latest), id: requestID)
            #expect(completed.state.summaryRecord?.loggedSets.count == 1)
            #expect(throws: CoachError.self) { try app.perform(.action(.restoreSession(latest))) }
            #expect(throws: CoachError.self) { try app.perform(log, from: current) }
            #expect(try app.active() == nil)
            #expect(try app.completed().count == 1)
        }
    }

    @Test("Retries after restart, finish and a new session produce no second write, reply or effects")
    func replayReceipts() throws {
        try withStore { store, directory in
            let startID = UUID(), setID = UUID(), finishID = UUID()
            let first = try store.perform(start, id: startID)
            let logged = try store.perform(log, from: first.state, id: setID)
            let restarted = WorkoutDatabase(directory: directory)
            let restored = try #require(try restarted.active())
            #expect(logged.state == .active(restored))
            let repeated = try restarted.perform(log, from: .active(restored), id: setID)
            #expect(repeated.duplicate)
            #expect(repeated.reply == nil)
            #expect(repeated.effects.isEmpty)
            #expect(repeated.state == logged.state)
            let done = try restarted.perform(finish, from: repeated.state, id: finishID)
            let finished = try #require(done.state.summaryRecord)
            let fresh = WorkoutDatabase(directory: directory)
            for (operation, id) in [(start, startID), (log, setID), (finish, finishID)] {
                let retry = try fresh.perform(operation, id: id)
                #expect(retry.duplicate && retry.state == .idle)
                #expect(retry.reply == nil && retry.effects.isEmpty)
            }
            #expect(try fresh.active() == nil)
            let next = try fresh.perform(start)
            let lateFinish = try fresh.perform(finish, from: next.state, id: finishID)
            #expect(lateFinish.duplicate && lateFinish.state == next.state)
            #expect(try fresh.active() == next.state.activeSession)
            #expect(try fresh.completed() == [finished])
            #expect(finished.loggedSets.count == 1)
        }
    }

    @Test("Legacy ISO 8601 JSON migrates atomically and cannot re-import over newer data")
    func migrateLegacy() throws {
        try withStore { store, directory in
            let legacy = JSONEncoder()
            legacy.dateEncodingStrategy = .iso8601
            let time = Date(timeIntervalSince1970: 500)
            let set = LoggedSet(exerciseIndex: 0, exerciseTemplateID: "old", exerciseTitle: "Row",
                                setIndex: 0, weightKg: 60, reps: 8, completedAt: time)
            let plan = StrengthExercisePlan(exerciseTemplateID: "old", title: "Row", sets: [])
            let record = CompletedWorkoutRecord(id: UUID(), kind: .strength, title: "Old workout",
                startedAt: time, endedAt: time.addingTimeInterval(60), activeDurationSeconds: 60,
                averageBPM: 101, maxBPM: 122, minBPM: 88, exercises: [plan], loggedSets: [set],
                totalVolumeKg: 480, syncState: .pending)
            let session = ActiveWorkoutSession(kind: .strength, title: "Unfinished", startedAt: time,
                strength: StrengthSessionData(exercises: [plan], loggedSets: [set]))
            let history = directory.appendingPathComponent("completed_workouts.json")
            let active = directory.appendingPathComponent("active_session.json")
            let settings = directory.appendingPathComponent("preferences.json")
            try legacy.encode([record]).write(to: history)
            try legacy.encode(session).write(to: active)
            try Data("{".utf8).write(to: settings)
            #expect(throws: DecodingError.self) { try store.active() }
            // A failed import must not leave partial rows or set the import marker.
            try legacy.encode([CompletedWorkoutRecord]()).write(to: history)
            let prefs = WorkoutPreferences(weightUnit: .lb, defaultRestSeconds: 120)
            try legacy.encode(prefs).write(to: settings)
            #expect(try store.completed().isEmpty)
            #expect(try store.active() == session)
            #expect(try store.preferences() == prefs)
            _ = try store.perform(.action(.discardWorkout), from: .active(session))
            try store.save(.default)
            try legacy.encode([record]).write(to: history)
            let reopened = WorkoutDatabase(directory: directory)
            #expect(try reopened.completed().isEmpty)
            #expect(try reopened.active() == nil)
            #expect(try reopened.preferences() == .default)

            // A crash between saving history and clearing active JSON must not reopen that workout.
            try withStore { other, path in
                var finished = session
                finished.id = record.id
                try legacy.encode([record]).write(to: path.appendingPathComponent("completed_workouts.json"))
                try legacy.encode(finished).write(to: path.appendingPathComponent("active_session.json"))
                #expect(try other.completed() == [record])
                #expect(try other.active() == nil)
            }
        }
    }

    @Test("Settings, aliases, memory and chat survive reopening and support removal")
    func preferences() throws {
        try withStore { store, directory in
            var settings = WorkoutPreferences(weightUnit: .lb, defaultRestSeconds: 150)
            settings.requireWakePhrase = true
            settings.voiceID = "example"
            settings.quietMode = true
            settings.coachingNotes = [CoachingNote(category: .goal, text: "Focus on shoulders")]
            try store.save(settings)
            let alias = WorkoutOperation.command(.alias("Rows", "Chest-supported rows"))
            let id = UUID()
            _ = try store.perform(alias, id: id)
            let turn = CoachTurn(id: id, sessionID: nil, question: "Rows?", answer: "Chest-supported rows", advisory: false)
            try store.saveTurns([turn])

            let fresh = WorkoutDatabase(directory: directory)
            settings.exerciseAliases = ["rows": "Chest-supported rows"]
            #expect(try fresh.preferences() == settings)
            #expect(try fresh.turns() == [turn])
            let session = try fresh.perform(.command(.start(title: "Back", exercise: "Rows")))
            #expect(session.state.activeSession?.strength?.currentExercise?.restSeconds == 150)
            #expect(session.state.activeSession?.strength?.currentExercise?.title.lowercased() == "chest-supported rows")

            try fresh.save(.default)
            try fresh.saveTurns([])
            let replay = try store.perform(alias, from: session.state, id: id)
            #expect(replay.duplicate && replay.reply == nil)
            #expect(try store.preferences() == .default)
            #expect(try store.turns().isEmpty)
        }
    }

    @Test("History keeps more than 100 sessions in reverse chronological order")
    func unboundedHistory() throws {
        try withStore { store, directory in
            var expected: [UUID] = []
            for index in 0..<105 {
                let now = TimeInterval(index * 60)
                let active = try store.perform(start, at: now).state
                let logged = try store.perform(log, from: active, at: now + 10).state
                let done = try store.perform(finish, from: logged, at: now + 30)
                expected.append(try #require(done.state.summaryRecord?.id))
            }
            let history = try WorkoutDatabase(directory: directory).completed()
            #expect(history.map(\.id) == Array(expected.reversed()))
            #expect(history.allSatisfy { $0.loggedSets.count == 1 })
        }
    }

    @Test("History edits reconcile IDs, names, set order and volume while preserving sync metadata")
    func editHistory() throws {
        try withStore { store, directory in
            let session = try store.perform(start).state
            let first = try store.perform(log, from: session).state
            let second = try store.perform(log, from: first).state
            let done = try store.perform(finish, from: second)
            var record = try #require(done.state.summaryRecord)
            let sync = HevySyncState.synced(hevyWorkoutID: "remote", syncedAt: Date(timeIntervalSince1970: 9000))
            _ = try store.setSyncState(sync, id: record.id)
            try #require(record.exercises.count == 1 && record.loggedSets.count == 2)
            record.title = "  Pull  "
            record.exercises[0].title = "Cable rows"
            record.exercises[0].notes = "Pause"
            record.loggedSets.removeFirst()
            record.loggedSets[0].weightKg = 65
            record.loggedSets[0].reps = 10
            record.loggedSets[0].partials = 2
            record.loggedSets[0].assisted = 1
            let edited = try store.edit(record)
            #expect(edited.title == "Pull")
            #expect(edited.totalVolumeKg == 455)
            #expect(edited.syncState == sync)
            let saved = try #require(edited.loggedSets.first)
            #expect(saved.id == record.loggedSets.first?.id)
            #expect(saved.exerciseTitle == "Cable rows")
            #expect(saved.exerciseTemplateID == "local:cable row")
            #expect(saved.setIndex == 0)

            var invalid = edited
            invalid.loggedSets[0].partials = 11
            #expect(throws: CoachError.self) { try store.edit(invalid) }
            invalid = edited
            invalid.loggedSets[0].exerciseIndex = 99
            #expect(throws: CoachError.self) { try store.edit(invalid) }
            invalid = edited
            invalid.id = UUID()
            #expect(throws: CoachError.self) { try store.edit(invalid) }

            let fresh = WorkoutDatabase(directory: directory)
            let history = try fresh.completed()
            #expect(history == [edited])
            #expect(TrainingHistory.matches("pulldowns", history: history).isEmpty)
            let selected = try fresh.execute(.command(.start(title: "Back", exercise: "Cable row")),
                state: .idle, preferences: .default, history: history)
            #expect(selected.state.activeSession?.strength?.pendingWeightKg == 65)
            #expect(selected.state.activeSession?.strength?.pendingReps == 10)
        }
    }
}

private extension WorkoutDatabase {
    func perform(_ operation: WorkoutOperation, from state: WorkoutSessionState = .idle, id: UUID = UUID(),
                 at seconds: TimeInterval = 1000) throws -> WorkoutTransition {
        try execute(operation, id: id, state: state, preferences: preferences(), history: [],
                    now: Date(timeIntervalSince1970: seconds))
    }
}

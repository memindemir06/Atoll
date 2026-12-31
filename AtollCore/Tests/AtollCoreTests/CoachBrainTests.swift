import XCTest
@testable import AtollCore

final class CoachBrainTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollCoachBrainTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Tool Catalog & Provider Schemas

    func testCatalogContainsAll26ToolsAndSerializesCleanly() throws {
        let expectedNames: Set<String> = [
            "start_workout", "select_exercise", "rename_exercise", "rename_workout",
            "link_exercises", "log_set", "log_linked_sets", "correct_last_set",
            "delete_last_set", "undo_last_action", "adjust_rest", "skip_or_disable_rest",
            "get_rest_remaining", "get_exercise_history", "get_exercise_progress",
            "get_workout_summary", "get_heart_rate", "add_exercise_note", "add_workout_note",
            "set_exercise_alias", "set_rest_preference", "update_coach_settings",
            "save_coaching_memory", "set_exercise_reminder", "finish_workout",
            "ask_clarification"
        ]
        XCTAssertEqual(CoachToolCatalog.tools.count, 26)
        XCTAssertEqual(Set(CoachToolCatalog.tools.map(\.name)), expectedNames)

        // OpenAI JSON serialization
        let openAI = CoachToolCatalog.openAIToolsJSON()
        XCTAssertEqual(openAI.count, 26)
        let openAIData = try JSONSerialization.data(withJSONObject: openAI)
        XCTAssertGreaterThan(openAIData.count, 100)
        let openAINames = Set(openAI.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        XCTAssertEqual(openAINames, expectedNames)

        // Gemini JSON serialization with uppercase types and no additionalProperties
        let gemini = CoachToolCatalog.geminiFunctionDeclarationsJSON()
        XCTAssertEqual(gemini.count, 26)
        let geminiData = try JSONSerialization.data(withJSONObject: gemini)
        XCTAssertGreaterThan(geminiData.count, 100)
        let geminiNames = Set(gemini.compactMap { $0["name"] as? String })
        XCTAssertEqual(geminiNames, expectedNames)

        func assertGeminiSchemaValid(_ node: Any, path: String) {
            if let dict = node as? [String: Any] {
                XCTAssertNil(dict["additionalProperties"], "Gemini schema must omit additionalProperties at \(path)")
                if let type = dict["type"] as? String {
                    XCTAssertEqual(type, type.uppercased(), "Gemini type must be uppercase at \(path): \(type)")
                }
                for (key, value) in dict {
                    assertGeminiSchemaValid(value, path: "\(path).\(key)")
                }
            } else if let array = node as? [Any] {
                for (idx, item) in array.enumerated() {
                    assertGeminiSchemaValid(item, path: "\(path)[\(idx)]")
                }
            }
        }
        for decl in gemini {
            if let params = decl["parameters"] {
                assertGeminiSchemaValid(params, path: decl["name"] as? String ?? "?")
            }
        }

        // System prompt includes zero-guess rule
        XCTAssertTrue(CoachToolCatalog.systemPrompt.contains("ask_clarification"))
    }

    func testDecodeAll26Tools() throws {
        // 1. start_workout
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("start_workout", #"{"title":"Push","exercise":"Bench Press"}"#), defaultUnit: .kg),
            .command(.start(title: "Push", exercise: "Bench Press"))
        )
        // 2. select_exercise
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("select_exercise", #"{"exercise":"Squat"}"#), defaultUnit: .kg),
            .command(.select("Squat"))
        )
        // 3. rename_exercise
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("rename_exercise", #"{"new_name":"Incline Press"}"#), defaultUnit: .kg),
            .command(.renameExercise("Incline Press"))
        )
        // 4. rename_workout
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("rename_workout", #"{"new_title":"Upper A"}"#), defaultUnit: .kg),
            .command(.renameWorkout("Upper A"))
        )
        // 5. link_exercises
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("link_exercises", #"{"exercise":"Cable Fly","method":"superset"}"#), defaultUnit: .kg),
            .command(.link("Cable Fly", .superset))
        )
        // 6. log_set with lb -> kg, perSide, partials, rir, rpe
        if case let .command(.set(input)) = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":45,"unit":"lb","load_kind":"perSide","reps":10,"partials":2,"rir":1,"rpe":9}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(input.weightKg ?? 0, WeightUnit.lb.toKg(45), accuracy: 0.0001)
            XCTAssertEqual(input.kind, .perSide)
            XCTAssertEqual(input.reps, 10)
            XCTAssertEqual(input.partials, 2)
            XCTAssertEqual(input.rir, 1)
            XCTAssertEqual(input.rpe, 9)
        } else {
            XCTFail("Expected log_set command")
        }
        // log_set stack stays dimensionless even when unit is lb
        if case let .command(.set(stackInput)) = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":12,"unit":"lb","load_kind":"stack","reps":12}"#),
            defaultUnit: .lb
        ) {
            XCTAssertEqual(stackInput.weightKg, 12)
            XCTAssertEqual(stackInput.kind, .stack)
        } else {
            XCTFail("Expected stack log_set command")
        }
        // 7. log_linked_sets drop & unilateral
        if case let .command(.group(sets, method)) = try CoachToolCatalog.decode(
            call("log_linked_sets", #"{"method":"drop","sets":[{"weight":60,"load_kind":"total","reps":8},{"weight":40,"load_kind":"total","reps":10}]}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(method, .drop)
            XCTAssertEqual(sets.count, 2)
            XCTAssertEqual(sets[0].weightKg, 60)
            XCTAssertEqual(sets[1].weightKg, 40)
        } else {
            XCTFail("Expected drop group command")
        }
        if case let .command(.group(uniSets, method)) = try CoachToolCatalog.decode(
            call("log_linked_sets", #"{"method":"unilateral","sets":[{"weight":14,"load_kind":"perDumbbell","reps":10,"side":"left"},{"weight":14,"load_kind":"perDumbbell","reps":9,"side":"right"}]}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(method, .unilateral)
            XCTAssertEqual(uniSets.map(\.side), [.left, .right])
        } else {
            XCTFail("Expected unilateral group command")
        }
        // 8. correct_last_set
        if case let .command(.correct(fix)) = try CoachToolCatalog.decode(
            call("correct_last_set", #"{"reps":11,"note":"clean rep"}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(fix.reps, 11)
            XCTAssertEqual(fix.note, "clean rep")
        } else {
            XCTFail("Expected correct command")
        }
        // 9. delete_last_set
        XCTAssertEqual(try CoachToolCatalog.decode(call("delete_last_set", "{}"), defaultUnit: .kg), .command(.deleteLast))
        // 10. undo_last_action
        XCTAssertEqual(try CoachToolCatalog.decode(call("undo_last_action", "{}"), defaultUnit: .kg), .command(.undo))
        // 11. adjust_rest
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("adjust_rest", #"{"seconds":30,"extend":true}"#), defaultUnit: .kg),
            .command(.rest(seconds: 30, extend: true))
        )
        // 12. skip_or_disable_rest
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("skip_or_disable_rest", #"{"mode":"skip"}"#), defaultUnit: .kg),
            .command(.skipRest)
        )
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("skip_or_disable_rest", #"{"mode":"no_rest_next"}"#), defaultUnit: .kg),
            .command(.noRest)
        )
        // 13. get_rest_remaining
        XCTAssertEqual(try CoachToolCatalog.decode(call("get_rest_remaining", "{}"), defaultUnit: .kg), .command(.restRemaining))
        // 14. get_exercise_history
        XCTAssertEqual(try CoachToolCatalog.decode(call("get_exercise_history", #"{"exercise":"Bench Press"}"#), defaultUnit: .kg), .command(.history))
        // 15. get_exercise_progress
        XCTAssertEqual(try CoachToolCatalog.decode(call("get_exercise_progress", "{}"), defaultUnit: .kg), .command(.progress))
        // 16. get_workout_summary
        XCTAssertEqual(try CoachToolCatalog.decode(call("get_workout_summary", "{}"), defaultUnit: .kg), .command(.summary))
        // 17. get_heart_rate
        XCTAssertEqual(try CoachToolCatalog.decode(call("get_heart_rate", "{}"), defaultUnit: .kg), .command(.heartRate))
        // 18. add_exercise_note
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("add_exercise_note", #"{"note":"Controlled eccentric"}"#), defaultUnit: .kg),
            .command(.note("Controlled eccentric"))
        )
        // 19. add_workout_note
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("add_workout_note", #"{"note":"Slept 6 hours"}"#), defaultUnit: .kg),
            .command(.workoutNote("Slept 6 hours"))
        )
        // 20. set_exercise_alias
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("set_exercise_alias", #"{"spoken_phrase":"incline db","canonical_exercise":"Incline Dumbbell Press"}"#), defaultUnit: .kg),
            .command(.alias("incline db", "Incline Dumbbell Press"))
        )
        // 21. set_rest_preference (all scopes)
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("set_rest_preference", #"{"seconds":120,"scope":"default"}"#), defaultUnit: .kg),
            .command(.defaultRest(120))
        )
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("set_rest_preference", #"{"seconds":180,"scope":"heavy_compounds"}"#), defaultUnit: .kg),
            .command(.heavyCompoundRest(180))
        )
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("set_rest_preference", #"{"seconds":90,"scope":"exercise","exercise":"Lateral Raise"}"#), defaultUnit: .kg),
            .command(.exerciseRest(seconds: 90, exercise: "Lateral Raise"))
        )
        // 22. update_coach_settings (multiple commands via decodeAll)
        let settingsCommands = try CoachToolCatalog.decodeAll(
            call("update_coach_settings", #"{"quiet_mode":true,"announce_rest":false,"announce_prs":true,"weight_unit":"lb"}"#),
            defaultUnit: .kg
        )
        XCTAssertEqual(settingsCommands, [
            .command(.quiet(true)),
            .command(.announceRest(false)),
            .command(.announcePRs(true)),
            .command(.unit(.lb))
        ])
        // 23. save_coaching_memory
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("save_coaching_memory", #"{"category":"constraint","text":"Left shoulder clicks on flat barbell press"}"#), defaultUnit: .kg),
            .command(.remember(.constraint, "Left shoulder clicks on flat barbell press"))
        )
        // 24. set_exercise_reminder
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("set_exercise_reminder", #"{"reminder":"Pin shoulders down"}"#), defaultUnit: .kg),
            .command(.reminder("Pin shoulders down"))
        )
        // 25. finish_workout
        XCTAssertEqual(try CoachToolCatalog.decode(call("finish_workout", "{}"), defaultUnit: .kg), .command(.finish))
        // 26. ask_clarification
        XCTAssertEqual(
            try CoachToolCatalog.decode(call("ask_clarification", #"{"question":"Was that 20 kg per dumbbell or total?"}"#), defaultUnit: .kg),
            .clarify("Was that 20 kg per dumbbell or total?")
        )
    }

    func testInvalidToolArgumentsThrowCoachError() {
        let invalidCalls: [CoachToolCall] = [
            call("log_set", #"{"weight":-10,"reps":8}"#),
            call("log_set", #"{"weight":40,"reps":-2}"#),
            call("log_set", #"{"weight":40,"reps":8.5}"#),
            call("log_set", #"{"seconds":0}"#),
            call("log_set", #"{"weight":40,"reps":8,"metres":-5}"#),
            call("log_set", #"{"weight":40,"reps":8,"rpe":11}"#),
            call("log_set", #"{"weight":40,"reps":8,"rpe":0.5}"#),
            call("log_set", #"{"weight":40,"reps":8,"rir":21}"#),
            call("log_set", #"{"weight":40,"reps":8,"rir":-1}"#),
            call("log_set", #"{"weight":10,"load_kind":"bodyweight","reps":8}"#),
            call("log_set", #"{"weight":40,"reps":8,"load_kind":"mystery"}"#),
            call("log_set", #"{"weight":40,"reps":8,"unit":"stone"}"#),
            call("log_set", #"{"weight":true,"reps":8}"#),
            call("select_exercise", #"{"exercise":"   "}"#),
            call("correct_last_set", "{}"),
            call("update_coach_settings", "{}"),
            call("save_coaching_memory", #"{"category":"invalid","text":"Hello"}"#),
            call("log_linked_sets", #"{"method":"superset","sets":[{"weight":20,"reps":8}]}"#),
            call("ask_clarification", #"{"question":""}"#),
            call("unknown_tool", "{}")
        ]

        for bad in invalidCalls {
            XCTAssertThrowsError(try CoachToolCatalog.decodeAll(bad, defaultUnit: .kg), "Expected error for \(bad.name): \(bad.argumentsJSON)") { error in
                XCTAssertTrue(error is CoachError, "Expected CoachError for \(bad.name), got \(error)")
            }
        }
    }

    // MARK: - Multi-Tool Database Commit & Zero-Write Clarification

    func testMultiToolSequenceCommitsAndClarificationDoesNotWrite() throws {
        let db = WorkoutDatabase(directory: tempDir)
        var state = WorkoutSessionState.idle
        var prefs = WorkoutPreferences.default
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let setup = try db.execute(
            .command(.start(title: "Upper Body", exercise: "Bench Press")),
            id: UUID(), state: state, preferences: prefs, history: [], now: now
        )
        state = setup.state
        prefs = setup.preferences

        // Multi-tool turn: log set + update rest preference + save coaching memory
        let calls = [
            call("log_set", #"{"weight":80,"load_kind":"total","reps":8,"rir":2}"#),
            call("set_rest_preference", #"{"seconds":150,"scope":"exercise","exercise":"Bench Press"}"#),
            call("save_coaching_memory", #"{"category":"preference","text":"Prefers paused reps on first bench set"}"#)
        ]

        for (idx, toolCall) in calls.enumerated() {
            let decoded = try CoachToolCatalog.decodeAll(toolCall, defaultUnit: prefs.weightUnit)
            for item in decoded {
                guard case .command(let cmd) = item else {
                    XCTFail("Unexpected clarify")
                    continue
                }
                let result = try db.execute(
                    .command(cmd),
                    id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(idx + 1)")!,
                    state: state,
                    preferences: prefs,
                    history: [],
                    now: now
                )
                state = result.state
                prefs = result.preferences
            }
        }

        // Verify persisted state in SQLite
        let active = try XCTUnwrap(try db.active())
        XCTAssertEqual(active.strength?.loggedSets.count, 1)
        XCTAssertEqual(active.strength?.loggedSets.first?.weightKg, 80)
        XCTAssertEqual(active.strength?.loggedSets.first?.reps, 8)
        XCTAssertEqual(active.strength?.loggedSets.first?.rir, 2)

        let savedPrefs = try db.preferences()
        XCTAssertEqual(savedPrefs.exerciseRestSeconds?["bench press"], 150)
        XCTAssertEqual(savedPrefs.coachingNotes?.count, 1)
        XCTAssertEqual(savedPrefs.coachingNotes?.first?.category, .preference)

        // ask_clarification causes zero writes
        let beforeActive = try db.active()
        let beforePrefs = try db.preferences()
        let clarifyDecoded = try CoachToolCatalog.decode(
            call("ask_clarification", #"{"question":"Was that 80 kg total or per side?"}"#),
            defaultUnit: prefs.weightUnit
        )
        if case .clarify(let question) = clarifyDecoded {
            XCTAssertFalse(question.isEmpty)
        } else {
            XCTFail("Expected clarify case")
        }
        XCTAssertEqual(try db.active(), beforeActive)
        XCTAssertEqual(try db.preferences(), beforePrefs)
    }

    // MARK: - Longitudinal Memory

    func testLongitudinalMemoryBuildContextAndMerge() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        func makeRecord(daysAgo: Double, title: String, weight: Double, reps: Int, note: String? = nil) -> CompletedWorkoutRecord {
            let start = now.addingTimeInterval(-daysAgo * 86_400)
            var plan = StrengthExercisePlan(exerciseTemplateID: "local:\(TrainingHistory.key(title))", title: title, restSeconds: 120, sets: [])
            plan.notes = note
            var set = LoggedSet(
                exerciseIndex: 0,
                exerciseTemplateID: plan.exerciseTemplateID,
                exerciseTitle: title,
                setIndex: 0,
                weightKg: weight,
                reps: reps,
                completedAt: start
            )
            set.loadKind = .total
            return CompletedWorkoutRecord(
                id: UUID(),
                kind: .strength,
                title: "Session",
                startedAt: start,
                endedAt: start.addingTimeInterval(3600),
                activeDurationSeconds: 3600,
                averageBPM: 132,
                maxBPM: 162,
                minBPM: 95,
                exercises: [plan],
                loggedSets: [set],
                totalVolumeKg: set.volumeKg
            )
        }

        let history = [
            makeRecord(daysAgo: 3, title: "Bench Press", weight: 85, reps: 5, note: "Felt strong"),
            makeRecord(daysAgo: 10, title: "Bench Press", weight: 80, reps: 6),
            makeRecord(daysAgo: 20, title: "Romanian Deadlift", weight: 100, reps: 8)
        ]

        var prefs = WorkoutPreferences.default
        prefs.exerciseAliases = ["rdl": "Romanian Deadlift"]
        prefs.exerciseRestSeconds = ["bench press": 150]
        prefs.exerciseReminders = ["bench press": "Keep elbows tucked"]
        prefs.coachingNotes = [
            CoachingNote(category: .goal, text: "Bench 100 kg for a single", date: now.addingTimeInterval(-86_400 * 14))
        ]

        var strength = StrengthSessionData(exercises: [
            StrengthExercisePlan(exerciseTemplateID: "local:bench press", title: "Bench Press", restSeconds: 150, sets: [])
        ])
        strength.pendingWeightKg = 85
        strength.pendingReps = 5
        strength.pendingKind = .total
        let session = ActiveWorkoutSession(kind: .strength, title: "Push", startedAt: now.addingTimeInterval(-900), strength: strength)

        let turns = [
            CoachTurn(id: UUID(), sessionID: session.id, question: "Last bench?", answer: "85 kg x 5", advisory: false, date: now.addingTimeInterval(-60))
        ]

        let context = LongitudinalMemory.buildContext(
            userMessage: "How's my RDL progressing too?",
            state: .active(session),
            history: history,
            preferences: prefs,
            conversation: turns,
            now: now
        )

        XCTAssertTrue(context.contains("ACTIVE_WORKOUT: Push"))
        XCTAssertTrue(context.contains("Bench Press:"))
        XCTAssertTrue(context.contains("Romanian Deadlift:"))
        XCTAssertTrue(context.contains("85 kg × 5"))
        XCTAssertTrue(context.contains("Est 1RM:"))
        XCTAssertTrue(context.contains("150s (override)"))
        XCTAssertTrue(context.contains("Aliases: rdl"))
        XCTAssertTrue(context.contains("Reminder: Keep elbows tucked"))
        XCTAssertTrue(context.contains("Felt strong"))
        XCTAssertTrue(context.contains("7d=1 sessions | 28d=3 sessions"))
        XCTAssertTrue(context.contains("[goal] Bench 100 kg for a single"))
        XCTAssertTrue(context.contains("Last bench?"))

        // Memory merge deduplication and filtering
        let existing = [
            CoachingNote(category: .constraint, text: "Left shoulder clicks on flat bench.", date: now)
        ]
        let candidates: [(CoachingNote.Category, String)] = [
            (.constraint, "left shoulder clicks on flat bench!"), // duplicate ignoring case/punctuation
            (.preference, "   "), // empty
            (.goal, "hi"), // too short (<4)
            (.goal, String(repeating: "a", count: 281)), // too long (>280)
            (.preference, "Prefers 3 minute rest on squats"),
            (.preference, "prefers 3 minute rest on squats.") // duplicate within candidates
        ]
        let merged = LongitudinalMemory.mergeExtractedMemories(candidates, into: existing, maxCount: 80, now: now)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].text, "Left shoulder clicks on flat bench.")
        XCTAssertEqual(merged[1].text, "Prefers 3 minute rest on squats")
    }

    // MARK: - Provider Budget Ledger

    func testProviderBudgetLedgerMathRolloverCapAndPersistence() throws {
        // gemini-2.5-flash-lite: $0.10 / $0.025 cached / $0.40 per 1M * 0.80 * 1.20
        let liteCost = ProviderBudgetLedger.estimateGBP(
            provider: "gemini",
            model: "gemini-2.5-flash-lite",
            inputTokens: 1_000_000,
            cachedInputTokens: 500_000,
            outputTokens: 1_000_000
        )
        let expectedLiteUSD = (500_000 * 0.10 + 500_000 * 0.025 + 1_000_000 * 0.40) / 1_000_000.0
        XCTAssertEqual(liteCost, expectedLiteUSD * 0.80 * 1.20, accuracy: 0.000001)

        // Custom and local are always £0.00
        XCTAssertEqual(
            ProviderBudgetLedger.estimateGBP(provider: "custom", model: "llama-3", inputTokens: 1_000_000, cachedInputTokens: 0, outputTokens: 1_000_000),
            0
        )

        // Unknown cloud model uses conservative fallback ($0.50 / $0.125 / $2.50)
        let unknownCost = ProviderBudgetLedger.estimateGBP(
            provider: "openai",
            model: "future-model-x",
            inputTokens: 1_000_000,
            cachedInputTokens: 0,
            outputTokens: 1_000_000
        )
        XCTAssertEqual(unknownCost, 3.0 * 0.80 * 1.20, accuracy: 0.000001)

        // Hard cap enforcement
        let jan = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let feb = Date(timeIntervalSince1970: 1_769_904_000) // 2026-02-01T00:00:00Z
        var ledger = ProviderBudgetLedger.empty(for: jan)
        XCTAssertEqual(ledger.monthKey, "2026-01")
        XCTAssertFalse(ledger.canSpend(limitGBP: 0, provider: "gemini", now: jan))
        XCTAssertTrue(ledger.canSpend(limitGBP: 0, provider: "custom", now: jan))
        XCTAssertTrue(ledger.canSpend(limitGBP: 0, provider: "local", now: jan))
        XCTAssertTrue(ledger.canSpend(limitGBP: 1, provider: "gemini", now: jan))

        // Record spend exceeding £1 limit
        _ = ledger.record(
            provider: "openai",
            model: "gpt-4.1-mini",
            inputTokens: 2_000_000,
            cachedInputTokens: 0,
            outputTokens: 500_000,
            now: jan
        )
        XCTAssertGreaterThan(ledger.estimatedGBP, 1.0)
        XCTAssertFalse(ledger.canSpend(limitGBP: 1, provider: "openai", now: jan))
        XCTAssertFalse(ledger.canSpend(limitGBP: 1, provider: "gemini", now: jan))
        XCTAssertTrue(ledger.canSpend(limitGBP: 1, provider: "custom", now: jan))

        // Month rollover resets active spend
        XCTAssertTrue(ledger.canSpend(limitGBP: 1, provider: "gemini", now: feb))
        ledger.record(provider: "gemini", model: "gemini-2.5-flash", inputTokens: 10_000, outputTokens: 2_000, now: feb)
        XCTAssertEqual(ledger.monthKey, "2026-02")
        XCTAssertEqual(ledger.requests, 1)
        XCTAssertEqual(ledger.byProvider.count, 1)
        XCTAssertNotNil(ledger.byProvider["gemini"])
        XCTAssertTrue(ledger.formattedSpendGBP.hasPrefix("£"))

        // SQLite persistence round-trip
        let db = WorkoutDatabase(directory: tempDir)
        let initial = try db.usageLedger()
        XCTAssertEqual(initial.requests, 0)
        try db.saveUsageLedger(ledger)
        let reloaded = try db.usageLedger()
        XCTAssertEqual(reloaded, ledger)
    }

    func testTranscriptionBillingAndSpokenReplyIgnoredOnDecode() throws {
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        var ledger = ProviderBudgetLedger.empty(for: now)
        let miniCost = ledger.recordTranscription(model: "gpt-4o-mini-transcribe", durationSeconds: 60, now: now)
        XCTAssertEqual(miniCost, 0.003 * 0.80 * 1.20, accuracy: 1e-8)
        let fullCost = ledger.recordTranscription(model: "gpt-4o-transcribe", durationSeconds: 60, now: now)
        XCTAssertEqual(fullCost, 0.006 * 0.80 * 1.20, accuracy: 1e-8)
        XCTAssertEqual(ledger.byProvider["openai_stt"]?.requests, 2)
        XCTAssertEqual(ledger.estimatedGBP, miniCost + fullCost, accuracy: 1e-8)

        let decoded = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":70,"load_kind":"total","reps":12,"spoken_reply":"Nice one, 70 for 12 locked in."}"#),
            defaultUnit: .kg
        )
        XCTAssertEqual(decoded, .command(.set(SetInput(weightKg: 70, kind: .total, reps: 12))))

        let responsesTools = CoachToolCatalog.openAIResponsesToolsJSON()
        XCTAssertEqual(responsesTools.count, 26)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(responsesTools))
        XCTAssertTrue(responsesTools.allSatisfy { ($0["type"] as? String) == "function" && $0["name"] is String && $0["parameters"] is [String: Any] && ($0["strict"] as? Bool) == false })

        let activeTools = CoachToolCatalog.openAIResponsesToolsJSON(isWorkoutActive: true)
        XCTAssertEqual(activeTools.count, 25)
        XCTAssertFalse(activeTools.contains { ($0["name"] as? String) == "start_workout" })

        let idleTools = CoachToolCatalog.openAIResponsesToolsJSON(isWorkoutActive: false)
        XCTAssertEqual(idleTools.count, 26)
        XCTAssertTrue(idleTools.contains { ($0["name"] as? String) == "start_workout" })
    }

    func testLogSetIgnoresZeroPlaceholdersWhilePreservingExplicitRIR() throws {
        // LLM zero placeholders and default "both" side on unset optional fields must decode cleanly.
        if case let .command(.set(input)) = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":45,"load_kind":"total","reps":10,"side":"both","rir":0,"rpe":0,"partials":0,"assisted":0,"seconds":0,"metres":0,"more_reps":0}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(input.weightKg, 45)
            XCTAssertEqual(input.kind, .total)
            XCTAssertEqual(input.reps, 10)
            XCTAssertNil(input.side)
            XCTAssertNil(input.rir)
            XCTAssertNil(input.rpe)
            XCTAssertNil(input.partials)
            XCTAssertNil(input.assisted)
            XCTAssertNil(input.seconds)
            XCTAssertNil(input.metres)
            XCTAssertNil(input.moreReps)
        } else {
            XCTFail("Expected log_set command")
        }

        // Explicit rir: 0 (set taken to failure) must be preserved when not accompanied by schema zero-fill.
        if case let .command(.set(failureInput)) = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":60,"load_kind":"total","reps":8,"rir":0}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(failureInput.rir, 0)
        } else {
            XCTFail("Expected log_set command with rir 0")
        }

        // Explicit unilateral side must still be preserved.
        if case let .command(.set(uniInput)) = try CoachToolCatalog.decode(
            call("log_set", #"{"weight":20,"load_kind":"perDumbbell","reps":10,"side":"left"}"#),
            defaultUnit: .kg
        ) {
            XCTAssertEqual(uniInput.side, .left)
        } else {
            XCTFail("Expected unilateral log_set command with side left")
        }
    }

    func testUndoReplyReportsRestoredExerciseAndSetCount() throws {
        let db = WorkoutDatabase(directory: tempDir)
        var state = WorkoutSessionState.idle
        var prefs = WorkoutPreferences.default
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        var step = try db.execute(.command(.start(title: "Chest", exercise: "Machine Chest Press")),
                                  id: UUID(), state: state, preferences: prefs, history: [], now: now)
        state = step.state; prefs = step.preferences
        step = try db.execute(.command(.set(SetInput(weightKg: 45, kind: .total, reps: 10))),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(10))
        state = step.state; prefs = step.preferences
        step = try db.execute(.command(.renameExercise("Cable Chest Fly")),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(20))
        state = step.state; prefs = step.preferences
        step = try db.execute(.command(.undo),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(30))
        XCTAssertEqual(step.reply, "Undone — back to Machine Chest Press (1 set logged).")
    }

    func testContextDeduplicationTurnTimingsAndSetPlusFinish() throws {
        // 1. includeRecentConversation: false omits RECENT_CONVERSATION block.
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let priorTurn = CoachTurn(id: UUID(), sessionID: nil, question: "Last bench?", answer: "85 kg x 5", advisory: false, date: now)
        let deduped = LongitudinalMemory.buildContext(
            userMessage: "70 for 10",
            state: .idle,
            history: [],
            preferences: .default,
            conversation: [priorTurn],
            now: now,
            includeRecentConversation: false
        )
        XCTAssertFalse(deduped.contains("RECENT_CONVERSATION:"))

        // 2. CoachTurn timing fields round-trip and decode legacy JSON cleanly.
        let timed = CoachTurn(id: UUID(), sessionID: nil, question: "70 for 10", answer: "Logged.",
                              advisory: false, date: now, sttMs: 820, llmMs: 0, ttsMs: 240, route: "local")
        let encoded = try JSONEncoder().encode(timed)
        let decoded = try JSONDecoder().decode(CoachTurn.self, from: encoded)
        XCTAssertEqual(decoded.sttMs, 820)
        XCTAssertEqual(decoded.llmMs, 0)
        XCTAssertEqual(decoded.ttsMs, 240)
        XCTAssertEqual(decoded.route, "local")

        let legacyJSON = #"{"id":"\#(UUID().uuidString)","question":"Hello","answer":"Hey!","advisory":false,"date":0}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(CoachTurn.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.sttMs)
        XCTAssertNil(legacyDecoded.llmMs)
        XCTAssertNil(legacyDecoded.ttsMs)
        XCTAssertNil(legacyDecoded.route)

        // 3. Combined [log_set(repeat_last: true), finish_workout] commits final set and closes workout.
        let db = WorkoutDatabase(directory: tempDir)
        var state = WorkoutSessionState.idle
        var prefs = WorkoutPreferences.default
        var step = try db.execute(.command(.start(title: "Back Day", exercise: "Pull-Ups")),
                                  id: UUID(), state: state, preferences: prefs, history: [], now: now)
        state = step.state; prefs = step.preferences
        step = try db.execute(.command(.set(SetInput(weightKg: 0, kind: .bodyweight, reps: 10))),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(10))
        state = step.state; prefs = step.preferences

        for (idx, tc) in [call("log_set", #"{"repeat_last":true}"#), call("finish_workout", "{}")].enumerated() {
            guard case .command(let cmd) = try CoachToolCatalog.decode(tc, defaultUnit: prefs.weightUnit) else {
                return XCTFail("Unexpected clarify for \(tc.name)")
            }
            step = try db.execute(.command(cmd),
                                  id: UUID(uuidString: "00000000-0000-0000-0000-00000000020\(idx + 1)")!,
                                  state: state, preferences: prefs, history: [], now: now.addingTimeInterval(Double(20 + idx)))
            state = step.state; prefs = step.preferences
        }
        XCTAssertNil(try db.active())
        let completed = try db.completed()
        XCTAssertEqual(completed.first?.loggedSets.count, 2)
        XCTAssertEqual(completed.first?.loggedSets.last?.loadKind, .bodyweight)
        XCTAssertEqual(completed.first?.loggedSets.last?.reps, 10)
    }

    func testRepeatLastPreservesExplicitRepsAndPartialsAndRejectsSplitAsExercise() throws {
        let db = WorkoutDatabase(directory: tempDir)
        var state = WorkoutSessionState.idle
        var prefs = WorkoutPreferences.default
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        var step = try db.execute(.command(.start(title: "Leg Day", exercise: "Leg Press")),
                                  id: UUID(), state: state, preferences: prefs, history: [], now: now)
        state = step.state; prefs = step.preferences

        // Workout split names must never be added as exercises.
        XCTAssertThrowsError(
            try db.execute(.command(.select("Leg Day")),
                           id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(5))
        ) { error in
            XCTAssertTrue(error is CoachError)
        }
        XCTAssertEqual(try db.active()?.strength?.exercises.map(\.title), ["Leg Press"])

        // Log 127 kg x 8, then send repeat_last: true alongside explicit reps: 10, partials: 2.
        step = try db.execute(.command(.set(SetInput(weightKg: 127, kind: .total, reps: 8))),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(10))
        state = step.state; prefs = step.preferences

        guard case .command(let repeatCmd) = try CoachToolCatalog.decode(
            call("log_set", #"{"repeat_last":true,"reps":10,"partials":2}"#),
            defaultUnit: prefs.weightUnit
        ) else {
            return XCTFail("Expected log_set command")
        }
        step = try db.execute(.command(repeatCmd),
                              id: UUID(), state: state, preferences: prefs, history: [], now: now.addingTimeInterval(20))
        let sets = try XCTUnwrap(try db.active()?.strength?.loggedSets)
        XCTAssertEqual(sets.count, 2)
        XCTAssertEqual(sets[1].weightKg, 127)
        XCTAssertEqual(sets[1].reps, 10)
        XCTAssertEqual(sets[1].partials, 2)
        XCTAssertEqual(sets[1].loadKind, .total)
    }

    func testEndToEndChestDayConversationPersistsExpectedSet() throws {
        let db = WorkoutDatabase(directory: tempDir)
        var state = WorkoutSessionState.idle
        var prefs = WorkoutPreferences.default
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let sequence: [CoachToolCall] = [
            call("start_workout", #"{"title":"Chest Day"}"#),
            call("select_exercise", #"{"exercise":"Chest Press Machine"}"#),
            call("log_set", #"{"weight":60,"load_kind":"total","reps":8,"rpe":0,"partials":0,"assisted":0,"seconds":0,"metres":0,"more_reps":0}"#),
            call("correct_last_set", #"{"reps":9,"rpe":0}"#),
            call("skip_or_disable_rest", #"{"mode":"skip"}"#),
            call("finish_workout", "{}")
        ]

        for (idx, toolCall) in sequence.enumerated() {
            let decoded = try CoachToolCatalog.decode(toolCall, defaultUnit: prefs.weightUnit)
            guard case .command(let cmd) = decoded else {
                return XCTFail("Unexpected clarify for \(toolCall.name)")
            }
            let result = try db.execute(
                .command(cmd),
                id: UUID(uuidString: "00000000-0000-0000-0000-00000000010\(idx + 1)")!,
                state: state,
                preferences: prefs,
                history: [],
                now: now.addingTimeInterval(Double(idx * 10))
            )
            state = result.state
            prefs = result.preferences
        }

        let completed = try db.completed()
        XCTAssertEqual(completed.count, 1)
        let workout = try XCTUnwrap(completed.first)
        XCTAssertEqual(workout.title, "Chest Day")
        XCTAssertEqual(workout.exercises.map(\.title), ["Chest Press Machine"])
        XCTAssertEqual(workout.loggedSets.count, 1)
        XCTAssertEqual(workout.loggedSets[0].weightKg, 60)
        XCTAssertEqual(workout.loggedSets[0].reps, 9)
        XCTAssertEqual(workout.loggedSets[0].loadKind, .total)
        XCTAssertNil(workout.loggedSets[0].rpe)
        XCTAssertNil(try db.active())
    }

    private func call(_ name: String, _ args: String) -> CoachToolCall {
        CoachToolCall(id: UUID().uuidString, name: name, argumentsJSON: args)
    }
}

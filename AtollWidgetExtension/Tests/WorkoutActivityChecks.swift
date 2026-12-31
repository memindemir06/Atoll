// The ActivityKit and AppIntents types require the iOS SDK. Run from the
// project root with a simulator booted. No app installation is required.
//
// xcrun --sdk iphonesimulator swiftc -parse-as-library -D ACTIVITY_CHECKS -target "$(uname -m)-apple-ios17.0-simulator" AtollCore/Sources/AtollCore/*.swift Shared/*.swift AtollWidgetExtension/Tests/WorkoutActivityChecks.swift -o /tmp/atoll-activity-checks
// xcrun simctl spawn booted /tmp/atoll-activity-checks
//
// This checks the action path from a rendered button through the real SQLite
// transaction. Actual widget rendering and taps still need a locked device.
#if ACTIVITY_CHECKS
import ActivityKit
import Foundation

@main struct WorkoutActivityChecks {
    @MainActor static func main() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("atoll-widget-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkoutPersistenceStore(directory: directory)
        let dispatcher = WorkoutActionDispatcher(store: store)
        let db = store.database
        let prefs = WorkoutPreferences.default
        typealias State = WorkoutActivityAttributes.ContentState
        func make(_ operation: WorkoutOperation) throws -> ActiveWorkoutSession {
            let state = try db.active().map(WorkoutSessionState.active) ?? .idle
            return try db.execute(operation, state: state, preferences: prefs, history: []).state.activeSession!
        }
        func current() throws -> State {
            try .from(session: db.active()!, preferences: prefs)
        }

        _ = try make(.action(.start(.quickStrength())))
        let empty = try current()
        precondition(empty.progress == nil && !empty.canLog && !empty.canUndo)
        await dispatcher.perform(.log, key: empty.actionKey!)
        let onEmpty = try current()
        precondition(onEmpty.actionKey == empty.actionKey)
        // Only the workout revision which created this button can consume it.
        // Reconnecting on cold launch alone must leave the button valid.
        let restored = try make(.action(.restoreSession(db.active()!)))
        precondition(restored.liveControlKey == empty.actionKey)
        _ = try make(.command(.select("lat pulldown")))
        let chosen = try current()
        precondition(chosen.progress == "1" && !chosen.canLog && chosen.latestText == nil)
        _ = try make(.command(.set(.init(weightKg: 20, kind: .perSide, reps: 8))))
        let resting = try current()
        precondition(resting.latestText?.contains("20 kg per side") == true && resting.progress == "2")
        let beforeEnd = resting.restEndsAt!
        precondition(resting.activityContent.staleDate == beforeEnd)
        await dispatcher.perform(.extend, key: resting.actionKey!)
        await dispatcher.perform(.extend, key: resting.actionKey!)
        let extended = try current()
        let saved = try db.active()!.strength!.loggedSets.last
        precondition(extended.restEndsAt == saved?.restUntil)
        precondition(extended.restEndsAt == beforeEnd.addingTimeInterval(30))
        let expired = try State.from(session: db.active()!, preferences: prefs, now: extended.restEndsAt!)
        precondition(!expired.isResting && expired.restInterval == nil && expired.activityContent.staleDate == nil)
        await dispatcher.perform(.skip, key: extended.actionKey!)
        let ready = try current()
        let skipped = try db.active()!.strength!.loggedSets.last
        precondition(skipped?.restUntil == nil)
        precondition(ready.canLog && !ready.isResting)
        await dispatcher.perform(.raiseReps, key: ready.actionKey!)
        await dispatcher.perform(.raiseReps, key: ready.actionKey!)
        let next = try current()
        precondition(next.reps == 9)
        await dispatcher.perform(.log, key: next.actionKey!)
        await dispatcher.perform(.log, key: next.actionKey!)
        let later = try current()
        precondition(later.actionKey != next.actionKey)
        let sets = try db.active()!.strength!.loggedSets
        precondition(sets.count == 2 && sets.last?.loadKind == .perSide && sets.last?.reps == 9)
        await dispatcher.perform(.undo, key: later.actionKey!)
        await dispatcher.perform(.undo, key: later.actionKey!)
        let corrected = try current()
        precondition(corrected.progress == "2" && !corrected.isResting && corrected.canUndo)
        _ = try make(.command(.group([.init(reps: 10, side: .left), .init(reps: 12, side: .right)], .unilateral)))
        let sides = try current()
        precondition(!sides.canLog && sides.latestText?.contains("L 10") == true && sides.latestText?.contains("R 12") == true)
        var pounds = prefs
        pounds.weightUnit = .lb
        let imperial = try State.from(session: db.active()!, preferences: pounds)
        precondition(imperial.latestText?.contains("lb per side") == true)
        let payload = try JSONEncoder().encode(sides)
        precondition(payload.count < 3000)
        let decoded = try JSONDecoder().decode(State.self, from: payload)
        precondition(sides == decoded)
        var pausedVoice = false
        dispatcher.pauseVoice = { pausedVoice = true }
        await dispatcher.perform(.pauseVoice, key: sides.actionKey!)
        precondition(pausedVoice)
        await dispatcher.perform(.finish, key: sides.actionKey!)
        await dispatcher.perform(.finish, key: sides.actionKey!)
        let count = try db.completed().count
        precondition(count == 1)
        _ = try make(.action(.start(.run())))
        await dispatcher.perform(.finish, key: sides.actionKey!)
        let run = try current()
        await dispatcher.perform(.pause, key: run.actionKey!)
        await dispatcher.perform(.pause, key: run.actionKey!)
        let paused = try current()
        precondition(paused.isPaused)
        await dispatcher.perform(.resume, key: paused.actionKey!)
        let resumed = try current()
        precondition(!resumed.isPaused)
        print("PASS: lock-screen controls, timer, stale keys, cold persistence, codec and cardio")
    }
}
#endif

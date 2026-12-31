import ActivityKit
import Foundation

/// App Intents use the running coordinator when available. LiveActivityIntent is
/// executed in the app process, so a cold launch can use the same local store.
@MainActor
public final class WorkoutActionDispatcher {
    public static let shared = WorkoutActionDispatcher()

    public weak var executor: WorkoutActionExecutor?
    var pauseVoice: (() -> Void)?
    var flushActivityUpdates: (() async -> Void)?

    public var pendingStartRequest: WorkoutStartRequest?
    private let store: WorkoutPersistenceStore

    init(store: WorkoutPersistenceStore = .shared) {
        self.store = store
    }

    @discardableResult
    public func dispatch(_ action: WorkoutAction) async -> WorkoutToolSummary {
        if let executor { return await executor.dispatch(action) }
        if case .start(let request) = action {
            pendingStartRequest = request
            return WorkoutToolSummary(stateKind: "starting")
        }
        return currentToolSummary()
    }

    public func consumePendingStartRequest() -> WorkoutStartRequest? {
        defer { pendingStartRequest = nil }
        return pendingStartRequest
    }

    public func currentToolSummary() -> WorkoutToolSummary {
        if let executor { return executor.currentToolSummary() }
        if let active = store.loadActiveSession() {
            return WorkoutSessionState.active(active).toolSummary()
        }
        return WorkoutToolSummary(stateKind: "idle")
    }

    /// Check the consumed revision before dispatch, including after cold start.
    /// The database transaction checks it again, independently of the UI.
    func perform(_ control: WorkoutControl, key: String) async {
        do {
            guard !key.isEmpty, let active = try store.database.active(),
                  key == active.liveControlKey else { return }
            if control == .pauseVoice {
                pauseVoice?()
                await flushActivityUpdates?()
                return
            }
            let preferences = try store.database.preferences()
            let state = WorkoutActivityAttributes.ContentState.from(session: active, preferences: preferences)
            guard let action = control.action(for: state, preferences: preferences) else { return }
            if let executor {
                let result = await executor.dispatch(action)
                // Do not return from perform() before the coalesced update is submitted.
                await flushActivityUpdates?()
                if result.stateKind == "save_failed" { await indicateFailure(key: key) }
            } else {
                try await dispatchHeadless(action, active: active, preferences: preferences)
            }
        } catch {
            await indicateFailure(key: key)
        }
    }

    private func indicateFailure(key: String) async {
        for activity in Activity<WorkoutActivityAttributes>.activities where activity.content.state.actionKey == key {
            var state = activity.content.state
            state.controlFailed = true
            await activity.update(state.activityContent)
        }
    }

    private func dispatchHeadless(
        _ action: WorkoutAction,
        active: ActiveWorkoutSession,
        preferences: WorkoutPreferences
    ) async throws {
        let change = try store.database.execute(.action(action), state: .active(active),
                                                 preferences: preferences, history: [])
        for activity in Activity<WorkoutActivityAttributes>.activities where activity.attributes.workoutID == active.id {
            if let updated = change.state.activeSession {
                let state = WorkoutActivityAttributes.ContentState.from(session: updated, preferences: change.preferences)
                await activity.update(state.activityContent)
            } else if change.effects.contains(.endLiveActivity) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}

extension WorkoutControl {
    /// Validate the same conditions as the visible buttons, even when iOS
    /// delivers a delayed intent after a timer reached zero.
    func action(for state: WorkoutActivityAttributes.ContentState, preferences: WorkoutPreferences) -> WorkoutAction? {
        switch self {
        case .pause: return state.isPaused ? nil : .pauseCardio
        case .resume: return state.isPaused ? .resumeCardio : nil
        case .finish: return .finishWorkout
        case .undo: return state.canUndo ? .undoLastSet : nil
        case .skip: return state.isResting ? .skipRest : nil
        case .extend: return state.isResting ? .extendRest(seconds: 30) : nil
        case .next: return state.hasNextExercise ? .nextExercise : nil
        case .log: return !state.isResting && state.canLog ? .logSet : nil
        case .lowerLoad, .raiseLoad:
            guard state.exerciseTitle != nil, !state.isResting, !state.isAllSetsCompleted,
                  state.needsDetails != true, state.pendingKind != .bodyweight else { return nil }
            let step = state.pendingKind == .stack ? 1 : preferences.effectiveStepKg
            return .adjustWeight(deltaKg: self == .lowerLoad ? -step : step)
        case .lowerReps, .raiseReps:
            guard state.exerciseTitle != nil, !state.isResting, !state.isAllSetsCompleted,
                  state.needsDetails != true else { return nil }
            return .adjustReps(delta: self == .lowerReps ? -1 : 1)
        case .pauseVoice: return nil
        }
    }
}

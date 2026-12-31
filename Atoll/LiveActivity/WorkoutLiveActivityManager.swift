import ActivityKit
import Foundation
import Observation
import UIKit

/// One workout at a time. Coalesce HR samples while an ActivityKit write is
/// pending, and never carry a queued update into a different workout.
@MainActor
@Observable
public final class WorkoutLiveActivityManager {
    private typealias WorkoutActivity = Activity<WorkoutActivityAttributes>
    private typealias State = WorkoutActivityAttributes.ContentState

    public private(set) var issue: String?
    @ObservationIgnored private weak var voice: WorkoutVoice?
    @ObservationIgnored private var currentActivity: WorkoutActivity?
    @ObservationIgnored private var endingIDs: Set<String> = []
    @ObservationIgnored private var stateObserverTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var pendingUpdateState: State?
    @ObservationIgnored private var latestState: State?
    @ObservationIgnored private var throttler = LiveActivityThrottler(minimumInterval: 1)

    public var isActivityActive: Bool {
        guard let activity = currentActivity else { return false }
        return activity.activityState == .active || activity.activityState == .stale
    }

    public init() {
        adoptExistingActivityIfNeeded()
        WorkoutActionDispatcher.shared.flushActivityUpdates = { [weak self] in
            await self?.inFlightUpdateTask?.value
        }
    }

    func observeVoice(_ voice: WorkoutVoice) {
        self.voice = voice
        voice.onStatusChange = { [weak self] in
            guard let self, let activity = self.currentActivity, var state = self.latestState else { return }
            let lastLabel = state.voiceLabel
            let lastEnabled = state.voiceEnabled
            self.includeVoice(in: &state)
            guard lastEnabled != state.voiceEnabled || lastLabel != state.voiceLabel else { return }
            self.enqueueUpdate(state, on: activity)
        }
        WorkoutActionDispatcher.shared.pauseVoice = { [weak voice] in
            voice?.stop()
        }
    }

    private func includeVoice(in state: inout State) {
        state.voiceEnabled = voice?.isEnabled == true
        guard let voice, voice.isEnabled else {
            state.voiceLabel = "Voice off"
            return
        }
        switch voice.status {
        case "Say “Hey Atoll”": state.voiceLabel = "Say “Hey Atoll”"
        case "Listening on device": state.voiceLabel = "Listening"
        case "Audio interrupted": state.voiceLabel = "Interrupted"
        default: state.voiceLabel = "Connecting"
        }
    }

    public func adoptExistingActivityIfNeeded(for workoutID: UUID? = nil) {
        if isActivityActive, workoutID == nil || currentActivity?.attributes.workoutID == workoutID { return }
        clearCurrentActivity()
        let existing = WorkoutActivity.activities.first {
            ($0.activityState == .active || $0.activityState == .stale) &&
            !endingIDs.contains($0.id) && (workoutID == nil || $0.attributes.workoutID == workoutID)
        }
        if let existing { observe(existing) }
    }

    public func start(
        session: ActiveWorkoutSession,
        preferences: WorkoutPreferences,
        deviceName: String
    ) async {
        // Restore by workout ID, not by the order returned by ActivityKit.
        // An existing activity can be refreshed from a cold background intent.
        adoptExistingActivityIfNeeded(for: session.id)
        for other in WorkoutActivity.activities where other.id != currentActivity?.id && endingIDs.insert(other.id).inserted {
            Task {
                await other.end(nil, dismissalPolicy: .immediate)
                endingIDs.remove(other.id)
            }
        }
        issue = nil
        if isActivityActive {
            update(session: session, preferences: preferences, force: true)
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            issue = "To see this workout on the Lock Screen, enable Live Activities for Atoll in Settings."
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        let attributes = WorkoutActivityAttributes(
            workoutID: session.id,
            kind: session.kind,
            title: String(session.title.unicodeScalars.prefix(80)),
            deviceName: String(deviceName.unicodeScalars.prefix(64)),
            sessionStartDate: session.startedAt,
            maxHeartRate: preferences.hrZones.maxHeartRate,
            weightUnit: preferences.weightUnit,
            weightStepKg: preferences.effectiveStepKg,
            targetDurationSeconds: session.cardio?.targetDurationSeconds
        )
        var state = State.from(session: session, preferences: preferences)
        includeVoice(in: &state)
        do {
            let activity = try WorkoutActivity.request(attributes: attributes, content: state.activityContent, pushType: nil)
            observe(activity)
            _ = shouldPush(state)
        } catch {
            issue = "Couldn’t start the Live Activity. " + error.localizedDescription
        }
    }

    public func update(session: ActiveWorkoutSession, preferences: WorkoutPreferences, force: Bool) {
        adoptExistingActivityIfNeeded(for: session.id)
        guard let activity = currentActivity else { return }
        var state = State.from(session: session, preferences: preferences)
        includeVoice(in: &state)
        guard shouldPush(state) || force else { return }
        enqueueUpdate(state, on: activity)
    }

    private func shouldPush(_ state: State) -> Bool {
        throttler.shouldPushUpdate(
            bpm: state.bpm,
            zone: state.zone,
            connectionState: state.connectionState,
            stateSignature: state.stateSignature + "|" + (state.actionKey ?? "") + "|" + String(state.sensorContactDetected)
        )
    }

    public func endAll(dismissalPolicy: ActivityUIDismissalPolicy = .immediate) async {
        issue = nil
        let ending = WorkoutActivity.activities.filter { endingIDs.insert($0.id).inserted }
        clearCurrentActivity()
        for activity in ending {
            await activity.end(nil, dismissalPolicy: dismissalPolicy)
            endingIDs.remove(activity.id)
        }
    }

    private func enqueueUpdate(_ state: State, on activity: WorkoutActivity) {
        latestState = state
        pendingUpdateState = state
        guard inFlightUpdateTask == nil else { return }
        inFlightUpdateTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.currentActivity?.id == activity.id, let next = self.pendingUpdateState {
                self.pendingUpdateState = nil
                await activity.update(next.activityContent)
            }
            if !Task.isCancelled { self.inFlightUpdateTask = nil }
        }
    }

    private func observe(_ activity: WorkoutActivity) {
        currentActivity = activity
        latestState = activity.content.state
        stateObserverTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled, let self, self.currentActivity?.id == activity.id else { return }
                if state == .dismissed || state == .ended {
                    self.clearCurrentActivity()
                    return
                }
            }
        }
    }

    private func clearCurrentActivity() {
        stateObserverTask?.cancel()
        stateObserverTask = nil
        inFlightUpdateTask?.cancel()
        inFlightUpdateTask = nil
        pendingUpdateState = nil
        latestState = nil
        currentActivity = nil
        throttler.reset()
    }
}

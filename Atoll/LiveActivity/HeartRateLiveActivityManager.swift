import ActivityKit
import Foundation

/// Errors thrown when starting a Live Activity fails.
public enum LiveActivityError: LocalizedError, Sendable {
    case activitiesDisabled
    case failedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .activitiesDisabled:
            return "Live Activities are disabled for Atoll. Enable them in iOS Settings → Atoll → Live Activities."
        case .failedToStart(let reason):
            return "Could not start Dynamic Island Live Activity: \(reason)"
        }
    }
}

/// Manages the lifecycle and throttled updates of the Heart Rate Live Activity on Dynamic Island & Lock Screen.
@MainActor
public final class HeartRateLiveActivityManager {
    private var currentActivity: Activity<HeartRateActivityAttributes>?
    private var throttler = LiveActivityThrottler(minimumInterval: 1.0)

    /// Marks the Live Activity stale if no fresh update arrives within 30 seconds.
    private let staleInterval: TimeInterval = 30.0

    public init() {
        adoptExistingActivityIfNeeded()
    }

    public var isActivityActive: Bool {
        currentActivity != nil
    }

    public var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// Re-attaches to an already-running Live Activity after app relaunch and cleans up any duplicates.
    public func adoptExistingActivityIfNeeded() {
        let running = Activity<HeartRateActivityAttributes>.activities
        guard let first = running.first else {
            currentActivity = nil
            return
        }
        currentActivity = first

        if running.count > 1 {
            for duplicate in running.dropFirst() {
                Task {
                    await duplicate.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    /// Starts a new Dynamic Island Live Activity (or replaces any existing one).
    public func start(
        deviceName: String,
        sessionStartDate: Date,
        maxHeartRate: Int,
        initialState: HeartRateActivityAttributes.ContentState
    ) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw LiveActivityError.activitiesDisabled
        }

        // End any stale/previous activities first so only one Dynamic Island pill exists.
        await endAll(finalState: nil, dismissalPolicy: .immediate)
        throttler.reset()

        let attributes = HeartRateActivityAttributes(
            deviceName: deviceName,
            sessionStartDate: sessionStartDate,
            maxHeartRate: maxHeartRate
        )
        let content = ActivityContent(
            state: initialState,
            staleDate: Date().addingTimeInterval(staleInterval)
        )

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            _ = throttler.shouldPushUpdate(
                bpm: initialState.bpm,
                zone: initialState.zone,
                connectionState: initialState.connectionState
            )
        } catch {
            throw LiveActivityError.failedToStart(error.localizedDescription)
        }
    }

    /// Pushes a throttled state update to the active Dynamic Island Live Activity.
    public func update(state: HeartRateActivityAttributes.ContentState, force: Bool = false) {
        if currentActivity == nil {
            adoptExistingActivityIfNeeded()
        }
        guard let activity = currentActivity else { return }

        if !force {
            let allowed = throttler.shouldPushUpdate(
                bpm: state.bpm,
                zone: state.zone,
                connectionState: state.connectionState
            )
            guard allowed else { return }
        }

        let content = ActivityContent(
            state: state,
            staleDate: Date().addingTimeInterval(staleInterval)
        )

        Task {
            await activity.update(content)
        }
    }

    /// Ends all active Atoll Live Activities.
    public func endAll(
        finalState: HeartRateActivityAttributes.ContentState?,
        dismissalPolicy: ActivityUIDismissalPolicy = .immediate
    ) async {
        let activities = Activity<HeartRateActivityAttributes>.activities
        let finalContent = finalState.map {
            ActivityContent(state: $0, staleDate: nil)
        }

        for activity in activities {
            await activity.end(finalContent, dismissalPolicy: dismissalPolicy)
        }
        currentActivity = nil
        throttler.reset()
    }
}

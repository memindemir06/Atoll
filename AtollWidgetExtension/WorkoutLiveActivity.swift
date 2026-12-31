import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private typealias WorkoutContext = ActivityViewContext<WorkoutActivityAttributes>
private let activeURL = URL(string: "atoll://active")!

private extension ActivityViewContext where Attributes == WorkoutActivityAttributes {
    var strength: Bool { attributes.kind == .strength }
    var heading: String { state.exerciseTitle ?? state.workoutTitle ?? attributes.title }
    var rest: ClosedRange<Date>? {
        // staleDate is the deadline. iOS can retire the controls even when the
        // coordinator is suspended. The timer itself also stops at zero.
        guard !isStale, let range = state.restInterval, range.upperBound > Date() else { return nil }
        return range
    }
    var hasPulse: Bool { !isStale && state.formattedBPM != "—" }
    var accent: Color {
        if rest != nil || state.isPaused { return .orange }
        return hasPulse ? state.zone.tintColor : .teal
    }
    var progressText: String {
        if state.isAllSetsCompleted { return "Complete" }
        if let progress = state.progress { return rest == nil ? "Set \(progress)" : "Next \(progress)" }
        return "Strength"
    }
    var pulseLabel: String {
        if state.isPaused { return "Paused" }
        if hasPulse { return state.zone.title }
        switch state.connectionState {
        case .connected: return state.sensorContactDetected ? "Waiting for HR" : "Check sensor"
        case .disconnected: return "No sensor"
        case .signalStale, .reconnecting: return state.connectionState.statusLabel
        }
    }
}

private extension String {
    /// Keep the load convention visible between the two stepper buttons.
    var compactLoad: String {
        replacingOccurrences(of: " per dumbbell", with: "/DB")
            .replacingOccurrences(of: " per side", with: "/side")
            .replacingOccurrences(of: " assistance", with: " assist")
    }
}

struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            WorkoutCard(context: context)
                .environment(\.colorScheme, .dark)
                .activityBackgroundTint(Color(red: 0.045, green: 0.063, blue: 0.077).opacity(0.96))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(activeURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(context.strength ? context.progressText : context.heading,
                              systemImage: context.attributes.kind.symbolName)
                            .font(.caption.bold())
                            .foregroundStyle(context.accent)
                        VoiceStatus(context: context)
                    }
                    .lineLimit(1)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 3) {
                        if let range = context.rest {
                            Text("Rest").font(.caption2.bold()).foregroundStyle(.orange)
                            RestCountdown(range: range, width: 74)
                                .font(.headline)
                        } else {
                            Elapsed(state: context.state)
                            if context.hasPulse {
                                Pulse(context: context)
                            } else if !context.strength {
                                Text(context.pulseLabel).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        if context.strength {
                            HStack(spacing: 10) {
                                Text(context.heading)
                                    .font(.subheadline.bold()).lineLimit(1)
                                Spacer(minLength: 0)
                                if context.rest != nil && context.hasPulse { Pulse(context: context) }
                            }
                            Performance(context: context)
                            StrengthActions(context: context, compact: true)
                        } else {
                            HStack {
                                Stats(context: context)
                                Spacer()
                                CardioActions(context: context, compact: true)
                            }
                        }
                    }
                    .padding(.horizontal, 5)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: context.rest != nil ? "timer" : context.state.isPaused ? "pause.fill" : context.attributes.kind.symbolName)
                        .foregroundStyle(context.accent)
                    if let progress = context.state.progress, context.rest == nil {
                        Text(progress).monospacedDigit()
                    }
                }
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .padding(.leading, 2)
            } compactTrailing: {
                if let range = context.rest {
                    RestCountdown(range: range, width: 48)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                } else if context.hasPulse {
                    Pulse(context: context)
                } else {
                    Elapsed(state: context.state, width: 48)
                }
            } minimal: {
                if context.rest != nil {
                    Image(systemName: "timer").foregroundStyle(.orange)
                } else if context.hasPulse {
                    Text(context.state.formattedBPM)
                        .font(.caption.bold().monospacedDigit())
                        .minimumScaleFactor(0.65)
                        .foregroundStyle(context.accent)
                } else {
                    Image(systemName: context.state.isPaused ? "pause.fill" : context.attributes.kind.symbolName)
                        .foregroundStyle(context.accent)
                }
            }
            .widgetURL(activeURL)
            .keylineTint(context.accent)
        }
    }
}

private struct WorkoutCard: View {
    let context: WorkoutContext

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                Image(systemName: context.attributes.kind.symbolName)
                    .foregroundStyle(.teal)
                Text(context.heading)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if context.strength && context.hasPulse {
                    Pulse(context: context)
                }
                Elapsed(state: context.state)
            }

            if context.strength {
                HStack(spacing: 8) {
                    if context.state.progress != nil {
                        Text(context.progressText)
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(.teal)
                    }
                    Performance(context: context)
                    Spacer(minLength: 0)
                    VoiceStatus(context: context)
                }
                StrengthActions(context: context)
            } else {
                HStack(spacing: 12) {
                    if context.hasPulse {
                        Pulse(context: context, large: true)
                    } else {
                        Text(context.pulseLabel).font(.caption.bold())
                    }
                    Spacer(minLength: 0)
                    Stats(context: context)
                }
                HStack(spacing: 8) {
                    VoiceStatus(context: context)
                    Spacer(minLength: 0)
                    CardioActions(context: context)
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 15)
        .padding(.vertical, 9)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct RestCountdown: View {
    let range: ClosedRange<Date>
    let width: CGFloat

    var body: some View {
        Text(timerInterval: range, pauseTime: range.upperBound, countsDown: true)
            .fontWeight(.bold)
            .monospacedDigit()
            .foregroundStyle(.orange)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(width: width, alignment: .trailing)
            .accessibilityLabel("Rest remaining")
    }
}

private struct Elapsed: View {
    let state: WorkoutActivityAttributes.ContentState
    var width: CGFloat = 60

    var body: some View {
        Group {
            if state.isPaused {
                Text(state.formattedPausedElapsed).foregroundStyle(.orange)
            } else {
                Text(state.elapsedStartDate, style: .timer)
            }
        }
        .font(.caption.bold().monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .multilineTextAlignment(.trailing)
        .frame(width: width, alignment: .trailing)
        .accessibilityLabel(state.isPaused ? "Paused time" : "Workout elapsed")
    }
}

private struct Pulse: View {
    let context: WorkoutContext
    var large = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "heart.fill").font(large ? .headline : .caption2)
            Text(context.state.formattedBPM)
                .font(large ? .title.bold() : .caption.bold())
                .monospacedDigit()
                .contentTransition(.numericText())
            if large {
                Text(context.pulseLabel)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(context.state.zone.tintColor)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(context.state.formattedBPM) beats per minute")
    }
}

private struct VoiceStatus: View {
    let context: WorkoutContext

    var body: some View {
        if context.state.voiceEnabled == true {
            Button(intent: WorkoutControlIntent(.pauseVoice, state: context.state)) {
                Label(context.state.voiceLabel ?? "Voice on", systemImage: "mic.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.teal)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pause voice")
        } else {
            Label("Voice off", systemImage: "mic.slash")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct Performance: View {
    let context: WorkoutContext

    var body: some View {
        Group {
            if context.state.controlFailed == true {
                Text("Couldn’t save · Open Atoll").foregroundStyle(.orange)
            } else if let latest = context.state.latestText {
                Text("Last \(latest.compactLoad)")
            } else if let previous = context.state.previousText {
                Text("Previous \(previous)")
            } else if context.state.exerciseTitle == nil {
                Text(context.state.voiceEnabled == true ? "Name your first exercise" : "Workout in progress")
            } else if context.state.needsDetails == true {
                Text("Add details in Atoll")
            } else {
                Text("Ready")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(context.rest == nil ? 1 : 2)
        .minimumScaleFactor(0.8)
        .layoutPriority(-1)
    }
}

private struct StrengthActions: View {
    let context: WorkoutContext
    var compact = false
    private var state: WorkoutActivityAttributes.ContentState { context.state }

    var body: some View {
        VStack(spacing: 5) {
            if state.actionKey == nil || state.controlFailed == true {
                openWorkout("Open workout")
            } else if let range = context.rest {
                HStack(spacing: 8) {
                    if !compact {
                        RestCountdown(range: range, width: 86)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                        Spacer(minLength: 0)
                    }
                    Button(intent: WorkoutControlIntent(.extend, state: state)) {
                        Text("+30 s").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).tint(.orange)
                    .accessibilityLabel("Extend rest by 30 seconds")
                    Button(intent: WorkoutControlIntent(.skip, state: state)) {
                        Text("Skip").frame(maxWidth: .infinity).foregroundStyle(.black)
                    }
                    .buttonStyle(.borderedProminent).tint(.teal)
                    .accessibilityLabel("Skip rest")
                    undo
                }
            } else if state.isAllSetsCompleted {
                HStack {
                    undo
                    primary(.finish, text: "Finish workout", symbol: "checkmark.circle.fill")
                }
            } else if state.exerciseTitle == nil {
                openWorkout("Choose an exercise")
            } else if state.needsDetails == true {
                HStack {
                    undo
                    openWorkout("Add set details")
                    next
                }
            } else {
                if !compact {
                    HStack(spacing: 8) {
                        if state.pendingKind == .bodyweight {
                            Text("Bodyweight")
                                .frame(maxWidth: .infinity)
                        } else {
                            stepper(text: state.hasLoad == true ? state.pendingLoadText?.compactLoad ?? "Weight" : "Weight",
                                    lower: .lowerLoad, raise: .raiseLoad, label: "weight")
                        }
                        Divider().frame(height: 18)
                        stepper(text: state.reps > 0 ? "\(state.reps) reps" : "Reps",
                                lower: .lowerReps, raise: .raiseReps, label: "reps")
                            .frame(maxWidth: 138)
                    }
                }
                HStack(spacing: 8) {
                    undo
                    if state.canLog {
                        if compact {
                            if state.pendingKind != .bodyweight {
                                iconButton(.lowerLoad, symbol: "minus", label: "Decrease weight")
                                iconButton(.raiseLoad, symbol: "plus", label: "Increase weight")
                            }
                            Button(intent: WorkoutControlIntent(.log, state: state)) {
                                Text("Log \(state.pendingLoadText?.compactLoad ?? "") × \(state.reps)")
                                    .frame(maxWidth: .infinity).foregroundStyle(.black)
                            }
                            .buttonStyle(.borderedProminent).tint(.teal)
                        } else {
                            primary(.log, text: "Log set", symbol: "checkmark")
                        }
                    } else {
                        openWorkout("Enter set in Atoll")
                    }
                    next
                }
            }
        }
        .font(.caption.bold().monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .buttonBorderShape(.capsule)
    }

    private func stepper(text: String, lower: WorkoutControl, raise: WorkoutControl, label: String) -> some View {
        HStack(spacing: 3) {
            iconButton(lower, symbol: "minus", label: "Decrease \(label)")
            Text(text).frame(maxWidth: .infinity)
            iconButton(raise, symbol: "plus", label: "Increase \(label)")
        }
    }

    @ViewBuilder private var undo: some View {
        if state.canUndo {
            iconButton(.undo, symbol: "arrow.uturn.backward", label: "Undo last set")
        }
    }

    @ViewBuilder private var next: some View {
        if state.hasNextExercise {
            iconButton(.next, symbol: "forward.end.fill", label: "Next exercise")
        }
    }

    private func iconButton(_ control: WorkoutControl, symbol: String, label: String) -> some View {
        Button(intent: WorkoutControlIntent(control, state: state)) {
            Image(systemName: symbol).frame(width: 14, height: 18)
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .accessibilityLabel(label)
    }

    private func primary(_ control: WorkoutControl, text: String, symbol: String) -> some View {
        Button(intent: WorkoutControlIntent(control, state: state)) {
            Label(text, systemImage: symbol).frame(maxWidth: .infinity).foregroundStyle(.black)
        }
        .buttonStyle(.borderedProminent)
        .tint(.teal)
    }

    private func openWorkout(_ text: String) -> some View {
        Link(destination: activeURL) {
            Label(text, systemImage: "arrow.up.right").foregroundStyle(.teal)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(.teal.opacity(0.14), in: Capsule())
        }
    }
}

private struct Stats: View {
    let context: WorkoutContext

    var body: some View {
        HStack(spacing: 14) {
            stat("Avg", value: context.state.averageBPM)
            stat("Max", value: context.state.maxBPM)
            if let target = context.attributes.targetDurationSeconds {
                stat("Goal", value: target / 60, suffix: "m")
            }
        }
    }

    private func stat(_ label: String, value: Int, suffix: String = "") -> some View {
        VStack(spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value > 0 ? "\(value)\(suffix)" : "—").font(.subheadline.bold().monospacedDigit())
        }
    }
}

private struct CardioActions: View {
    let context: WorkoutContext
    var compact = false

    var body: some View {
        if context.state.actionKey == nil || context.state.controlFailed == true {
            Link("Open Atoll", destination: activeURL)
        } else {
            let paused = context.state.isPaused
            Button(intent: WorkoutControlIntent(paused ? .resume : .pause, state: context.state)) {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                    .font(.caption.bold()).foregroundStyle(.black)
            }
            .buttonStyle(.borderedProminent)
            .tint(paused ? .teal : .orange)
            if !compact {
                Button(intent: WorkoutControlIntent(.finish, state: context.state)) {
                    Label("Finish", systemImage: "stop.fill").font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
    }
}

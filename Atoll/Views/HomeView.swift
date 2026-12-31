import SwiftUI

struct HomeView: View {
    @Bindable var coordinator: WorkoutSessionCoordinator
    @State private var showingScanner = false
    @State private var showingChat = false
    @State private var showingSettings = false
    @State private var cardioTargetMinutes: Int = 0

    var body: some View {
        NavigationStack {
            Group {
                switch coordinator.sessionState {
                case .idle:
                    idleLauncherView
                case .active(let session):
                    ActiveWorkoutCompanionView(
                        coordinator: coordinator,
                        session: session,
                        onOpenScanner: { showingScanner = true },
                        showingChat: $showingChat
                    )
                case .summary(let record):
                    SessionSummaryView(coordinator: coordinator, record: record)
                }
            }
            .background(Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea())
            .navigationTitle("Atoll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { TrainingHistoryView(coordinator: coordinator) } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingScanner = true
                    } label: {
                        Image(systemName: coordinator.hasSavedSensor ? "heart.circle.fill" : "dot.radiowaves.left.and.right")
                            .foregroundStyle(coordinator.hasSavedSensor ? .teal : .secondary)
                    }
                    .accessibilityLabel("Fitbit Sensor")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showingChat) { CoachChat(coordinator: coordinator) }
            .sheet(isPresented: $showingScanner) {
                DeviceScannerSheet(coordinator: coordinator)
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(coordinator: coordinator)
            }
            .alert(
                "Atoll",
                isPresented: Binding(
                    get: { coordinator.alertMessage != nil },
                    set: { if !$0 { coordinator.alertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { coordinator.alertMessage = nil }
            } message: {
                Text(coordinator.alertMessage ?? "")
            }
        }
    }

    // MARK: - Idle Launcher (Minimalist, Zero Background HR)

    private var idleLauncherView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VoiceControl(coordinator: coordinator, showChat: $showingChat, large: true)
                idleStatusRow

                if coordinator.isHevyConfigured && !coordinator.unsyncedWorkouts.isEmpty {
                    unsyncedBanner
                }

                // Quick Start Sessions
                VStack(alignment: .leading, spacing: 10) {
                    Text("QUICK START")
                        .font(.caption.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        quickStartCard(
                            title: "Strength",
                            subtitle: "Quick session",
                            symbol: "dumbbell.fill",
                            tint: .teal
                        ) {
                            Task { _ = await coordinator.dispatch(.start(.quickStrength(defaultRestSeconds: coordinator.preferences.defaultRestSeconds))) }
                        }

                        quickStartCard(
                            title: "Run",
                            subtitle: cardioTargetMinutes > 0 ? "\(cardioTargetMinutes)m goal" : "Open run",
                            symbol: "figure.run",
                            tint: .orange
                        ) {
                            let target = cardioTargetMinutes > 0 ? cardioTargetMinutes * 60 : nil
                            Task { _ = await coordinator.dispatch(.start(.run(targetDurationSeconds: target))) }
                        }

                        quickStartCard(
                            title: "Cardio",
                            subtitle: cardioTargetMinutes > 0 ? "\(cardioTargetMinutes)m goal" : "Open HR",
                            symbol: "heart.circle.fill",
                            tint: .pink
                        ) {
                            let target = cardioTargetMinutes > 0 ? cardioTargetMinutes * 60 : nil
                            Task { _ = await coordinator.dispatch(.start(.cardio(targetDurationSeconds: target))) }
                        }
                    }

                    // Optional cardio target duration selector
                    HStack {
                        Text("Cardio Goal")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Cardio Goal", selection: $cardioTargetMinutes) {
                            Text("Open").tag(0)
                            Text("20m").tag(20)
                            Text("30m").tag(30)
                            Text("45m").tag(45)
                            Text("60m").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 230)
                    }
                    .padding(.top, 2)
                }

                // Only surface previously configured routines.
                if coordinator.isHevyConfigured {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("HEVY ROUTINES")
                            .font(.caption.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if coordinator.isHevyConfigured {
                            Button {
                                Task { await coordinator.refreshHevyLibrary() }
                            } label: {
                                if coordinator.isRefreshingHevy {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Sync", systemImage: "arrow.clockwise")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .foregroundStyle(.teal)
                        }
                    }

                    if coordinator.cachedRoutines.isEmpty {
                        Button {
                            Task { await coordinator.refreshHevyLibrary() }
                        } label: {
                            HStack {
                                Text("Tap to fetch your Hevy routines")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.teal)
                            }
                            .padding(14)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    } else {
                        VStack(spacing: 8) {
                            ForEach(coordinator.cachedRoutines) { routine in
                                Button {
                                    Task { _ = await coordinator.dispatch(.start(.hevyRoutine(routine))) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(routine.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                            Text("\(routine.exercises.count) exercises · \(routine.totalSetCount) sets")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.teal)
                                            .padding(8)
                                            .background(Color.teal.opacity(0.16), in: Circle())
                                    }
                                    .padding(14)
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    private var idleStatusRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
            Text("Idle · HR monitoring off")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                showingScanner = true
            } label: {
                Text(coordinator.savedSensorName ?? "Pair Fitbit")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var unsyncedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.and.arrow.up")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(coordinator.unsyncedWorkouts.count) workout(s) awaiting Hevy sync")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Saved locally until uploaded.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Retry") {
                Task { await coordinator.retryUnsyncedWorkouts() }
            }
            .font(.caption.weight(.bold))
            .buttonStyle(.bordered)
            .tint(.orange)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func quickStartCard(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

// MARK: - Minimal Active Companion View (Mirrors Lock Screen Controls)

private struct ActiveWorkoutCompanionView: View {
    let coordinator: WorkoutSessionCoordinator
    let session: ActiveWorkoutSession
    let onOpenScanner: () -> Void
    @Binding var showingChat: Bool
    @State private var discard = false
    @State private var editingTitle = false
    @State private var newTitle = ""

    private var accent: Color {
        session.hrConnectionState == .connected ? session.hrZone.tintColor : .teal
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Button {
                        newTitle = session.title
                        editingTitle = true
                    } label: {
                        Text(session.title).font(.title2.bold()).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Rename workout")
                    .alert("Rename workout", isPresented: $editingTitle) {
                        TextField("Name", text: $newTitle)
                        Button("Cancel", role: .cancel) {}
                        Button("Save") { Task { await coordinator.perform(.renameWorkout(newTitle)) } }
                    }
                    Spacer()
                    Text(session.startedAt, style: .timer).monospacedDigit().fixedSize()
                }
                if coordinator.recoveredWorkout {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Unfinished workout", systemImage: "arrow.counterclockwise").font(.headline)
                        Text("Your sets are safe. Start voice again when you’re ready.").font(.subheadline)
                        HStack {
                            Button("Resume") { coordinator.resumeWorkout() }.buttonStyle(.borderedProminent)
                            Button("Discard", role: .destructive) { discard = true }.buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(.teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                    .confirmationDialog("Discard this workout and all its sets?", isPresented: $discard, titleVisibility: .visible) {
                        Button("Discard workout", role: .destructive) { Task { _ = await coordinator.dispatch(.discardWorkout) } }
                    }
                }
                VoiceControl(coordinator: coordinator, showChat: $showingChat)
                // Compact Live HR + Sensor Pill
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(accent)
                        Text(session.hrCurrentBPM > 0 ? "\(session.hrCurrentBPM)" : "--")
                            .font(.title.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                        Text("BPM")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(session.hrCurrentBPM > 0 ? session.hrZone.shortLabel : "")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.16), in: Capsule())
                    }
                    Spacer()
                    Button(coordinator.hasSavedSensor || coordinator.isDemoModeEnabled ? session.hrConnectionState.statusLabel : "Pair sensor") {
                        onOpenScanner()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(session.hrConnectionState.statusColor)
                }
                .padding(14)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if let strength = session.strength {
                    if strength.currentExercise?.sets.isEmpty != false {
                        OpenStrengthView(coordinator: coordinator, strength: strength)
                    } else {
                        strengthControls(strength)
                    }
                } else if let cardio = session.cardio {
                    cardioControls(cardio)
                }

                Text(coordinator.voice.isEnabled ? "Say “Hey Atoll” after a pause. Tap the mic to stop listening." : "Start voice before locking your iPhone for hands-free logging.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)

                Button(role: .destructive) {
                    Task { _ = await coordinator.dispatch(.finishWorkout) }
                } label: {
                    Label("Finish Workout", systemImage: "stop.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func strengthControls(_ strength: StrengthSessionData) -> some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strength.currentExercise?.title ?? session.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    HStack(spacing: 6) {
                        Text("Set \(strength.currentSetDisplayNumber)/\(max(1, strength.totalPlannedSetsInCurrentExercise))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.teal)
                        if let prev = strength.previousForCurrentSet?.formatted(unit: coordinator.preferences.weightUnit) {
                            Text("· Prev \(prev)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
            }

            if case .resting(let startedAt, let endsAt) = strength.phase {
                VStack(spacing: 10) {
                    Text("REST")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                    Text(timerInterval: startedAt...max(startedAt, endsAt), countsDown: true)
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)

                    HStack(spacing: 10) {
                        Button("+30s") {
                            Task { _ = await coordinator.dispatch(.extendRest(seconds: 30)) }
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)

                        Button("Skip Rest") {
                            Task { _ = await coordinator.dispatch(.skipRest) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                HStack(spacing: 12) {
                    stepperTile(
                        title: coordinator.preferences.weightUnit.symbol.uppercased(),
                        value: coordinator.preferences.weightUnit.formatCompactNumber(kg: strength.pendingWeightKg),
                        onMinus: { Task { _ = await coordinator.dispatch(.adjustWeight(deltaKg: -coordinator.preferences.effectiveStepKg)) } },
                        onPlus: { Task { _ = await coordinator.dispatch(.adjustWeight(deltaKg: coordinator.preferences.effectiveStepKg)) } }
                    )

                    stepperTile(
                        title: "REPS",
                        value: "\(strength.pendingReps)",
                        onMinus: { Task { _ = await coordinator.dispatch(.adjustReps(delta: -1)) } },
                        onPlus: { Task { _ = await coordinator.dispatch(.adjustReps(delta: 1)) } }
                    )
                }

                Button {
                    Task { _ = await coordinator.dispatch(.logSet) }
                } label: {
                    Label("Log Set", systemImage: "checkmark")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }

            HStack(spacing: 10) {
                Button {
                    Task { _ = await coordinator.dispatch(.undoLastSet) }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(strength.loggedSets.isEmpty)

                Button {
                    Task { _ = await coordinator.dispatch(.nextExercise) }
                } label: {
                    Label("Next Exercise", systemImage: "forward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!strength.hasMoreExercises)
            }
            .font(.caption.weight(.semibold))
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func cardioControls(_ cardio: CardioSessionData) -> some View {
        VStack(spacing: 14) {
            if cardio.phase.isPaused {
                let secs = Int(cardio.accumulatedActiveSeconds)
                Text(String(format: "%d:%02d", secs / 60, secs % 60))
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.orange)
            } else {
                Text(cardio.effectiveTimerStartDate(at: Date()), style: .timer)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }

            HStack(spacing: 24) {
                statMini("AVG HR", session.hrAverageBPM > 0 ? "\(session.hrAverageBPM)" : "--")
                statMini("MAX HR", session.hrMaxBPM > 0 ? "\(session.hrMaxBPM)" : "--")
                if let target = cardio.targetDurationSeconds {
                    statMini("GOAL", "\(target / 60)m")
                }
            }

            Button {
                Task { _ = await coordinator.dispatch(.toggleCardioPause) }
            } label: {
                Label(
                    cardio.phase.isPaused ? "Resume" : "Pause",
                    systemImage: cardio.phase.isPaused ? "play.fill" : "pause.fill"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(cardio.phase.isPaused ? .teal : .orange)
        }
        .padding(18)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func stepperTile(title: String, value: String, onMinus: @escaping () -> Void, onPlus: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            HStack {
                Button(action: onMinus) {
                    Image(systemName: "minus")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
                Spacer()
                Text(value)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onPlus) {
                    Image(systemName: "plus")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func statMini(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Post-Workout Summary View

private struct SessionSummaryView: View {
    let coordinator: WorkoutSessionCoordinator
    let record: CompletedWorkoutRecord

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.teal)
                    Text(record.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text("Saved on this iPhone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                HStack(spacing: 10) {
                    summaryTile("DURATION", formattedDuration(record.activeDurationSeconds))
                    summaryTile("AVG HR", record.averageBPM > 0 ? "\(record.averageBPM)" : "--")
                    summaryTile("MAX HR", record.maxBPM > 0 ? "\(record.maxBPM)" : "--")
                }

                if record.kind == .strength {
                    HStack(spacing: 10) {
                        summaryTile("SETS", "\(record.loggedSets.count)")
                        if record.totalVolumeKg > 0 { summaryTile("TOTAL LOAD", coordinator.preferences.weightUnit.formatWeight(kg: record.totalVolumeKg)) }
                    }

                    if record.syncState != .notApplicable { hevySyncStatusCard }
                }

                Button {
                    Task { _ = await coordinator.dispatch(.dismissSummary) }
                } label: {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private var hevySyncStatusCard: some View {
        HStack(spacing: 12) {
            switch record.syncState {
            case .notApplicable:
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
                Text("No sets logged — skipped Hevy upload.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .pending, .uploading:
                ProgressView().controlSize(.small)
                Text("Uploading workout to Hevy...")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            case .synced:
                Image(systemName: "checkmark.icloud.fill")
                    .foregroundStyle(.green)
                Text("Synced to Hevy")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            case .failed(let reason, _):
                Image(systemName: "exclamationmark.icloud.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hevy upload pending")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Retry") {
                    Task { await coordinator.retryUpload(workoutID: record.id) }
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func summaryTile(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

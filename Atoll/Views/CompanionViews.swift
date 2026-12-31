import SwiftUI

struct VoiceControl: View {
    let coordinator: WorkoutSessionCoordinator
    @Binding var showChat: Bool
    var large = false
    private var voice: WorkoutVoice { coordinator.voice }
    private var enabled: Bool { voice.isEnabled }

    private var isThinking: Bool { voice.isProcessingTurn || coordinator.isThinking }

    var body: some View {
        VStack(spacing: 12) {
            if large {
                Text("Start a workout")
                    .font(.largeTitle.bold())
                Button(action: toggle) {
                    ZStack {
                        Circle().stroke(.teal.opacity(0.12), lineWidth: 1)
                        Circle().fill(.teal.opacity(0.12)).padding(10)
                        Circle().fill(voice.isSpeaking ? Color.orange.gradient : Color.teal.gradient).padding(21)
                        Image(systemName: iconName)
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(.black)
                    }
                    .frame(width: 132, height: 132)
                }
                .accessibilityLabel(accessibilityTitle)
                Text(statusHeadline)
                    .font(.headline).foregroundStyle(voice.isSpeaking ? .orange : .teal)
                Text(voice.transcript.isEmpty ? "“Back day, starting with pulldowns”" : voice.transcript)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button { showChat = true } label: {
                    Label("Type instead", systemImage: "keyboard")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            } else {
                HStack(spacing: 12) {
                    Button(action: toggle) {
                        HStack(spacing: 12) {
                            Image(systemName: iconName)
                                .frame(width: 44, height: 44)
                                .background(voice.isSpeaking ? Color.orange : Color.teal, in: Circle()).foregroundStyle(.black)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(statusHeadline).font(.headline)
                                Text(statusSubtitle)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button { showChat = true } label: {
                        Label("Chat", systemImage: "bubble.left")
                    }
                    .buttonStyle(.bordered)
                }
                if !voice.transcript.isEmpty {
                    Text(voice.transcript).foregroundStyle(.secondary)
                } else if isThinking {
                    ProgressView("Thinking…")
                } else if let turn = coordinator.conversation.last, turn.sessionID == coordinator.sessionState.activeSession?.id {
                    Button { showChat = true } label: {
                        Text(turn.answer).font(.subheadline).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            }
            if !enabled && voice.status != "Voice off" {
                Text(voice.status).font(.footnote).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, large ? 14 : 0)
    }

    private var iconName: String {
        if voice.isSpeaking { return "waveform.slash" }
        if isThinking { return "xmark" }
        if enabled { return voice.tapToSpeak ? "stop.fill" : "pause.fill" }
        return "mic.fill"
    }

    private var statusHeadline: String {
        if voice.isSpeaking { return "Speaking…" }
        if isThinking { return "Thinking…" }
        if enabled { return voice.status }
        return "Tap to speak"
    }

    private var statusSubtitle: String {
        if voice.isSpeaking { return "Tap to stop" }
        if isThinking { return "Tap to cancel" }
        if enabled { return voice.tapToSpeak ? "Tap when done (or pause)" : "Tap to pause" }
        return voice.tapToSpeak ? "Single turn · mic stops after reply" : "Hands-free listening"
    }

    private var accessibilityTitle: String {
        if voice.isSpeaking { return "Stop speaking" }
        if isThinking { return "Cancel" }
        if enabled { return voice.tapToSpeak ? "Finish speaking" : "Pause voice" }
        return "Tap to speak"
    }

    private func toggle() {
        if voice.isSpeaking {
            voice.interrupt()
        } else if voice.isProcessingTurn {
            coordinator.cancelReasoning()
            voice.stop()
        } else if enabled {
            if voice.tapToSpeak {
                voice.finishTapToSpeak()
            } else {
                voice.stop()
            }
        } else {
            coordinator.resumeWorkout()
            Task { await voice.start() }
        }
    }
}

struct CoachChat: View {
    let coordinator: WorkoutSessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if coordinator.conversation.isEmpty {
                            Text("Use the same words you’d say out loud.")
                                .foregroundStyle(.secondary).font(.subheadline)
                            ForEach(suggestions, id: \.self) { example in
                                Button(example) { draft = example }
                                    .buttonStyle(.bordered)
                            }
                        }
                        ForEach(coordinator.conversation) { turn in
                            Text(turn.question)
                                .padding(12).background(.teal.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 36)
                            VStack(alignment: .leading, spacing: 4) {
                                if turn.advisory { Text("Coaching").font(.caption.bold()).foregroundStyle(.teal) }
                                Text(turn.answer).textSelection(.enabled).accessibilityIdentifier("coachReply")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 30)
                            .id(turn.id)
                        }
                        if coordinator.isThinking {
                            if !coordinator.partialAnswer.isEmpty { Text(coordinator.partialAnswer) }
                            HStack {
                                ProgressView("Thinking…")
                                Button("Stop") { coordinator.cancelReasoning() }
                            }
                        }
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: coordinator.conversation.last?.id, initial: true) { _, id in
                    if let id { reader.scrollTo(id, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .bottom) {
                    TextField("Message Atoll", text: $draft, axis: .vertical)
                        .accessibilityIdentifier("coachInput")
                        .lineLimit(1...4).focused($focused)
                        .padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 20))
                    Button {
                        let text = draft
                        draft = ""
                        Task { await coordinator.respond(to: text) }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Send")
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
            .navigationTitle(coordinator.sessionState.activeSession?.strength?.currentExercise?.title ?? "Atoll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { focused = true }
        }
        .tint(.teal)
    }

    private var suggestions: [String] {
        coordinator.sessionState.isActive
            ? ["Switch to cable rows", "70 for twelve", "What did I do last time?"]
            : ["Back day, starting with pulldowns", "Start a workout", "Workout summary"]
    }
}

struct OpenStrengthView: View {
    let coordinator: WorkoutSessionCoordinator
    let strength: StrengthSessionData
    @State private var switching = false
    @State private var editPlan: StrengthExercisePlan?
    @State private var removing: LoggedSet?
    @State private var editing: LoggedSet?
    @State private var adding: LoggedSet?

    private var unit: WeightUnit { coordinator.preferences.weightUnit }
    private var current: StrengthExercisePlan? { strength.currentExercise }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button { switching = true } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current == nil ? "FIRST EXERCISE" : "SET \(strength.progressLabel)")
                            .font(.caption.bold()).tracking(1).foregroundStyle(.teal)
                        Text(current?.title ?? "Choose an exercise")
                            .font(.title2.bold()).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: current == nil ? "plus.circle.fill" : "arrow.left.arrow.right")
                        .font(.title3).foregroundStyle(.teal)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let current {
                if let last = TrainingHistory.matches(current.title, history: coordinator.completedWorkouts).first {
                    Text("Last time  \(TrainingHistory.performance(last, unit: unit))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let notes = current.notes { Text(notes).font(.subheadline).foregroundStyle(.secondary) }
                Button { editPlan = current } label: {
                    Label("Edit exercise · \(current.restSeconds)s rest", systemImage: "pencil")
                        .font(.subheadline)
                }
                if case let .resting(start, end) = strength.phase {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("REST").font(.caption.bold()).tracking(1)
                            Text(timerInterval: start...max(end, start), countsDown: true)
                                .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                        }
                        Spacer()
                        Button("+30s") { Task { await coordinator.perform(.rest(seconds: 30, extend: true)) } }
                            .buttonStyle(.bordered)
                        Button("Skip") { Task { await coordinator.perform(.skipRest) } }
                            .buttonStyle(.borderedProminent)
                    }
                    .tint(.orange).foregroundStyle(.orange)
                    .padding(14).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                }
                let logged = strength.loggedSets.filter { $0.exerciseIndex == strength.currentExerciseIndex }
                if !logged.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(logged.reversed()) { set in
                            Button { editing = set } label: {
                                HStack(spacing: 14) {
                                    Text("\(set.setIndex + 1)").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(set.display(unit: unit)).multilineTextAlignment(.leading)
                                        if let method = set.method { Text(method.title).font(.caption).foregroundStyle(.teal) }
                                        if let note = set.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Image(systemName: "pencil").foregroundStyle(.teal)
                                }
                                .font(.body.monospacedDigit())
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .contextMenu {
                                Button("Edit set", systemImage: "pencil") { editing = set }
                                Button("Delete set", systemImage: "trash", role: .destructive) { removing = set }
                            }
                            Divider()
                        }
                    }
                }
                HStack {
                    Button {
                        var set = LoggedSet(exerciseIndex: strength.currentExerciseIndex,
                                            exerciseTemplateID: current.exerciseTemplateID, exerciseTitle: current.title,
                                            setIndex: strength.currentSetIndex, weightKg: strength.pendingWeightKg,
                                            reps: strength.pendingReps)
                        set.loadKind = strength.pendingKind
                        adding = set
                    } label: {
                        Label("Add set", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { Task { await coordinator.perform(.undo) } } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    .disabled(coordinator.sessionState.activeSession?.undoHistory?.isEmpty != false)
                }
                .controlSize(.large)
            } else {
                Text("Try “Starting with lat pulldowns”. You can switch exercises at any time.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(16).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
        .confirmationDialog("Delete this set?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
            Button("Delete set", role: .destructive) { Task { await coordinator.perform(.deleteSet(item.id)) } }
        }
        .sheet(item: $editPlan) { plan in
            ExerciseEditor(coordinator: coordinator, draft: plan)
        }
        .sheet(isPresented: $switching) { ExercisePicker(coordinator: coordinator) }
        .sheet(item: $editing) { set in
            SetEditorView(set: set, unit: unit) { try coordinator.saveActiveSet($0) }
        }
        .sheet(item: $adding) { set in
            SetEditorView(set: set, unit: unit, adding: true) { try coordinator.addManualSet($0) }
        }
    }
}

private struct ExercisePicker: View {
    let coordinator: WorkoutSessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = coordinator.sessionState.activeSession?.strength?.exercises ?? []
        let earlier = coordinator.completedWorkouts.flatMap(\.exercises)
        let names = Set((session + earlier).map(\.title))
        NavigationStack {
            List {
                Section {
                    TextField("Exercise name", text: $query).submitLabel(.done)
                        .onSubmit { if !title.isEmpty { select(title) } }
                    Button("Use this exercise") { select(title) }.disabled(title.isEmpty)
                }
                Section("Your exercises") {
                    ForEach(names.sorted().filter { title.isEmpty || $0.localizedCaseInsensitiveContains(title) }, id: \.self) { name in
                        Button(name) { select(name) }
                    }
                }
            }
            .navigationTitle("Switch exercise").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func select(_ name: String) {
        dismiss()
        Task { await coordinator.perform(.select(name)) }
    }
}

private struct ExerciseEditor: View {
    let coordinator: WorkoutSessionCoordinator
    @State var draft: StrengthExercisePlan
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Exercise name", text: $draft.title)
                TextField("Technique notes", text: Binding(get: { draft.notes ?? "" }, set: { draft.notes = $0 }), axis: .vertical)
                Stepper("Rest \(draft.restSeconds) seconds", value: $draft.restSeconds, in: 15...600, step: 15)
            }
            .navigationTitle("Edit exercise").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        dismiss()
                        Task { await coordinator.perform(.editExercise(id: draft.id, title: draft.title, notes: draft.notes, restSeconds: draft.restSeconds)) }
                    }.disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

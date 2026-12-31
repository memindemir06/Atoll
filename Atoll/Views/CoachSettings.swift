import AVFoundation
import SwiftUI

struct CoachSettings: View {
    let coordinator: WorkoutSessionCoordinator
    private var voice: WorkoutVoice { coordinator.voice }
    private var prefs: WorkoutPreferences { coordinator.preferences }
    @State private var confirmClear = false
    @State private var coachAPIKeyInput = ""
    @State private var coachKeySavedNotice = false

    private func preference<T>(_ path: WritableKeyPath<WorkoutPreferences,T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { prefs[keyPath: path] ?? fallback }, set: { value in
            coordinator.updatePreferences { $0[keyPath: path] = value }
        })
    }

    var body: some View {
        Section {
            Picker("Listening mode", selection: preference(\.tapToSpeak, true)) {
                Text("Tap to speak (saves cost)").tag(true)
                Text("Continuous listening").tag(false)
            }
            if (prefs.tapToSpeak ?? true) == false {
                Toggle("Start voice with workouts", isOn: preference(\.autoVoice, false))
                Toggle("Always require “Hey Atoll”", isOn: preference(\.requireWakePhrase, false))
            }
            NavigationLink("Voice and audio") { audio }
        } header: {
            Text("Hands-free training")
        } footer: {
            if prefs.tapToSpeak ?? true {
                Text("Tap the mic to speak one command. Listening stops automatically when you pause or tap again, keeping audio costs minimal and the mic off between sets.")
            } else {
                Text("Tap the mic before locking your phone. Say “Hey Atoll” after 12 seconds of silence. Anyone nearby can be heard during a follow-up. Use strict wake in busy gyms.")
            }
        }
        Section {
            Toggle("Quiet mode", isOn: preference(\.quietMode, false))
            Toggle("Announce end of rest", isOn: preference(\.announceRest, true))
            Toggle("Announce rep records", isOn: preference(\.announcePRs, false)).disabled(prefs.quietMode == true)
            Toggle("Read a short summary", isOn: preference(\.showSpokenSummary, false)).disabled(prefs.quietMode == true)
        } header: {
            Text("Spoken cues")
        } footer: {
            Text("Cues need an active voice session. Quiet mode keeps confirmations and timers short. Coaching replies stay in chat.")
        }
        Section {
            NavigationLink("Memory and exercise preferences") { MemoryView(coordinator: coordinator) }
            NavigationLink("On-device AI and usage") { usage }
            Toggle("Keep chat between launches", isOn: preference(\.keepChat, false))
            Button("Clear chat", role: .destructive) { confirmClear = true }
                .disabled(coordinator.conversation.isEmpty)
                .confirmationDialog("Clear the conversation from this iPhone?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear chat", role: .destructive) { coordinator.clearConversation() }
                }
        } header: {
            Text("Coaching and privacy")
        } footer: {
            Text("Up to 60 exchanges can be saved locally. Switching retention off removes saved chat. Workouts and explicit memories are kept separately. Atoll doesn’t save microphone audio.")
        }
    }

    private var audio: some View {
        Form {
            Section {
                Picker("Speaking engine", selection: preference(\.ttsEngine, "phonon")) {
                    Text("Gradium Phonon (On-Device)").tag("phonon")
                    Text("Apple Speech").tag("apple")
                }
                if (prefs.ttsEngine ?? "phonon") == "phonon" {
                    LabeledContent("Phonon status", value: voice.phononSynth.statusDescription)
                    if let progress = voice.phononSynth.downloadProgress {
                        ProgressView(value: progress)
                    }
                    if !voice.phononSynth.availableVoices.isEmpty {
                        Picker("Phonon voice", selection: preference(\.phononVoice, PhononVoiceSynthesizer.defaultVoicePreference)) {
                            ForEach(voice.phononSynth.availableVoices, id: \.self) { name in
                                Text(name.capitalized).tag(name)
                            }
                        }
                        .pickerStyle(.navigationLink)
                    } else {
                        LabeledContent("Default voice", value: (prefs.phononVoice ?? PhononVoiceSynthesizer.defaultVoicePreference).capitalized)
                    }
                    Button(voice.phononSynth.isModelReady ? "Reload Phonon voice" : (voice.phononSynth.isDownloadedOnDisk ? "Load Phonon voice" : "Download Phonon English")) {
                        Task { await voice.preparePhonon(forceReload: voice.phononSynth.isModelReady) }
                    }
                    .disabled(voice.phononSynth.isPreparing || voice.isEnabled)
                } else {
                    Picker("Apple voice", selection: preference(\.voiceID, "")) {
                        Text("Automatic").tag("")
                        ForEach(WorkoutVoice.availableVoices, id: \.identifier) { voice in
                            Text("\(voice.name) · \(voice.language)" + (voice.quality == .premium ? " · Premium" : voice.quality == .enhanced ? " · Enhanced" : ""))
                                .tag(voice.identifier)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Speaking speed")
                        Spacer()
                        Text(String(format: "%.2f×", prefs.speechRate ?? 1.08))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: preference(\.speechRate, 1.08), in: 0.85...1.35, step: 0.05)
                }
                Button("Preview voice", systemImage: "speaker.wave.2") { voice.preview() }.disabled(voice.isEnabled)
                Toggle("Subtle wake & log cues", isOn: preference(\.earconsEnabled, true))
                Toggle("Prefer iPhone microphone", isOn: preference(\.preferPhoneMic, false))
            } header: {
                Text("Voice output")
            } footer: {
                Text("Phonon loads automatically from disk on launch (no re-download after updates) and defaults to Alfie UK. Turn off Prefer iPhone microphone to use your Bluetooth headset mic.")
            }
            Section {
                Picker("Speech recognition", selection: preference(\.sttEngine, "openaiTranscribe")) {
                    Text("OpenAI Transcribe + Silero VAD").tag("openaiTranscribe")
                    Text("Apple SpeechAnalyzer (On-Device)").tag("appleSpeech")
                    Text("FluidAudio Parakeet (On-Device)").tag("fluidAudio")
                }
                if (prefs.sttEngine ?? "openaiTranscribe") == "openaiTranscribe" {
                    Picker("Transcription model", selection: preference(\.openAITranscribeModel, "gpt-4o-transcribe")) {
                        Text("gpt-4o-transcribe (~30p/mo, recommended)").tag("gpt-4o-transcribe")
                        Text("gpt-4o-mini-transcribe (~15p/mo)").tag("gpt-4o-mini-transcribe")
                    }
                    LabeledContent("Silero VAD", value: voice.fluidStore.isVADReady ? "Ready (local)" : "Energy fallback")
                } else if (prefs.sttEngine ?? "") == "fluidAudio" {
                    LabeledContent("Parakeet status", value: voice.fluidStore.preparationStatus)
                    Button(voice.fluidStore.isModelsReady ? "Models ready" : "Prepare Parakeet & Silero VAD") {
                        Task { await voice.prepareFluidAudio() }
                    }
                    .disabled(voice.fluidStore.isPreparing || voice.isEnabled)
                    Toggle("Silero VAD noise gate", isOn: preference(\.useSileroVAD, true))
                }
                if #available(iOS 26, *) {
                    Button("Prepare offline Apple English") { Task { await voice.prepareEnglish() } }
                        .disabled(voice.isPreparing || voice.isEnabled)
                    if !voice.preparationStatus.isEmpty { Text(voice.preparationStatus) }
                }
            } header: {
                Text("Speech input")
            } footer: {
                Text("OpenAI Transcribe + local Silero VAD is far stronger for non-native English accents and gym terminology while uploading zero silence (~15–30p/month). Falls back automatically to Apple on-device speech when offline.")
            }
            Section {
                LabeledContent("Microphone", value: voice.status)
                if !voice.currentRoute.isEmpty { Text(voice.currentRoute) }
                ForEach(voice.diagnostics.indices, id: \.self) { index in
                    Text(voice.diagnostics[index]).font(.footnote.monospacedDigit()).textSelection(.enabled)
                }
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iPhone permissions", destination: url)
                }
            } header: {
                Text("Latest voice session")
            } footer: {
                Text("Timing estimates come from software events. Bluetooth delay and audible response time need a separate listening test. Diagnostics reset on relaunch.")
            }
        }
        .navigationTitle("Voice and audio")
        .onAppear {
            voice.fluidStore.refreshAvailability()
        }
    }

    private var usage: some View {
        let provider = prefs.coachProvider ?? CoachBrainProvider.local.rawValue
        let ledger = coordinator.budgetLedger.effective()
        return Form {
            Section {
                Picker("Coaching brain", selection: preference(\.coachProvider, CoachBrainProvider.local.rawValue)) {
                    Text("On-Device Only").tag(CoachBrainProvider.local.rawValue)
                    Text("Google Gemini").tag(CoachBrainProvider.gemini.rawValue)
                    Text("OpenAI").tag(CoachBrainProvider.openai.rawValue)
                    Text("Custom Endpoint").tag(CoachBrainProvider.custom.rawValue)
                }
                .onChange(of: provider) { _, newValue in
                    coachAPIKeyInput = coordinator.currentCoachAPIKey(for: newValue)
                    coachKeySavedNotice = false
                }
                LabeledContent("Active status", value: coordinator.coachProviderStatus)
                if let err = coordinator.lastCoachError, !err.isEmpty {
                    Text("Last error: \(err)")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
                if (provider == CoachBrainProvider.openai.rawValue || provider == CoachBrainProvider.gemini.rawValue),
                   (prefs.monthlyLimitGBP ?? 0) == 0 {
                    Text("Monthly limit is £0 — raise it to £1+ to enable cloud requests.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if provider == CoachBrainProvider.gemini.rawValue {
                    Picker("Model", selection: preference(\.coachModel, "gemini-2.5-flash")) {
                        Text("gemini-2.5-flash (Recommended)").tag("gemini-2.5-flash")
                        Text("gemini-3.1-flash-lite (Fast & Cheap)").tag("gemini-3.1-flash-lite")
                        Text("gemini-2.5-flash-lite (Cheapest)").tag("gemini-2.5-flash-lite")
                    }
                } else if provider == CoachBrainProvider.openai.rawValue {
                    Picker("Model", selection: preference(\.coachModel, "gpt-6-luna")) {
                        Text("gpt-6-luna (Recommended)").tag("gpt-6-luna")
                        Text("gpt-4.1-mini").tag("gpt-4.1-mini")
                        Text("gpt-4.1-nano").tag("gpt-4.1-nano")
                    }
                } else if provider == CoachBrainProvider.custom.rawValue {
                    TextField("Base URL (e.g. http://mac.local:8080/v1)", text: preference(\.customCoachEndpoint, ""))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("Model name", text: preference(\.coachModel, "local-model"))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                if provider != CoachBrainProvider.local.rawValue {
                    SecureField(provider == CoachBrainProvider.custom.rawValue ? "Optional API key" : "API key (stored in Keychain)", text: $coachAPIKeyInput)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button(coachKeySavedNotice ? "Key saved" : "Save API key") {
                        coordinator.saveCoachAPIKey(coachAPIKeyInput, for: provider)
                        coachKeySavedNotice = true
                    }
                }
                Picker("Offline fallback", selection: preference(\.useLocalCoach, true)) {
                    Text("Apple Intelligence").tag(true)
                    Text("Local rules only").tag(false)
                }
                Toggle("Natural AI replies for all turns", isOn: preference(\.naturalCoachReplies, false))
                Toggle("Learn memories after workouts", isOn: preference(\.autoExtractMemories, true))
                LabeledContent("On-device model", value: LocalCoach.available ? "Available" : "Unavailable")
                LabeledContent("Speech output", value: voice.activeTTSLabel)
            } header: {
                Text("Intelligence & tools")
            } footer: {
                Text("Crisp shorthand (“70 for 12”, “skip rest”) always executes locally in milliseconds for £0. The coaching brain handles natural phrasing, multi-tool turns and long-term coaching memory, and asks back instead of guessing. All API keys stay in iOS Keychain.")
            }
            Section {
                LabeledContent("Spoken turns", value: "\(coordinator.usage.count(.speech))")
                LabeledContent("Typed turns", value: "\(coordinator.usage.count(.text))")
                LabeledContent("Model requests", value: "\(ledger.requests)")
                LabeledContent("Tokens (in / out)", value: "\(ledger.inputTokens) / \(ledger.outputTokens)")
                LabeledContent("Estimated spend", value: ledger.formattedSpendGBP)
                Stepper("Monthly limit £\(prefs.monthlyLimitGBP ?? 0)", value: preference(\.monthlyLimitGBP, 0), in: 0...10)
            } header: {
                Text("This month")
            } footer: {
                Text("At the monthly limit, cloud requests pause automatically and Atoll falls back to on-device rules and Apple Intelligence. Custom local endpoints always count as £0.00.")
            }
        }
        .navigationTitle("AI and usage")
        .onAppear {
            coachAPIKeyInput = coordinator.currentCoachAPIKey(for: provider)
            coachKeySavedNotice = false
        }
    }
}

private struct MemoryView: View {
    let coordinator: WorkoutSessionCoordinator
    private var prefs: WorkoutPreferences { coordinator.preferences }
    @State private var editing: CoachingNote?
    @State private var rule: Rule?

    struct Rule: Identifiable {
        enum Kind: String { case alias = "Alias", rest = "Rest", reminder = "Reminder" }
        let id = UUID()
        let kind: Kind
        var original = ""
        var key = ""
        var value = ""
        var seconds = 90
    }

    var body: some View {
        List {
            Section {
                Button("Add memory", systemImage: "plus") { editing = CoachingNote(category: .goal, text: "") }
                ForEach((prefs.coachingNotes ?? []).reversed()) { note in
                    Button { editing = note } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.category.rawValue.capitalized + " · " + note.date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption).foregroundStyle(.teal)
                            Text(note.text).foregroundStyle(.primary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { coordinator.updatePreferences { $0.coachingNotes?.removeAll { $0.id == note.id } } }
                    }
                }
            } header: {
                Text("Your notes")
            } footer: {
                Text("Save a goal, constraint, preference or decision here or say “Remember that…”. Coaching suggestions aren’t saved as facts. Tap to edit or swipe to delete.")
            }
            Section("Exercise preferences") {
                if let rest = prefs.heavyCompoundRestSeconds {
                    Stepper("Compound lifts · \(rest)s", value: Binding(get: { rest }, set: { n in coordinator.updatePreferences { $0.heavyCompoundRestSeconds = n } }), in: 15...600, step: 15)
                    Button("Remove compound rest", role: .destructive) { coordinator.updatePreferences { $0.heavyCompoundRestSeconds = nil } }
                } else {
                    Button("Set compound rest") { coordinator.updatePreferences { $0.heavyCompoundRestSeconds = 180 } }
                }
                rules(.rest, values: (prefs.exerciseRestSeconds ?? [:]).mapValues { String($0) })
                rules(.alias, values: prefs.exerciseAliases ?? [:])
                rules(.reminder, values: prefs.exerciseReminders ?? [:])
            }
        }
        .navigationTitle("Memory")
        .sheet(item: $editing) { note in NoteEditor(coordinator: coordinator, draft: note) }
        .sheet(item: $rule) { rule in RuleEditor(coordinator: coordinator, draft: rule) }
    }

    @ViewBuilder
    private func rules(_ kind: Rule.Kind, values: [String:String]) -> some View {
        Button("Add " + kind.rawValue.lowercased(), systemImage: "plus") { rule = Rule(kind: kind) }
        ForEach(values.keys.sorted(), id: \.self) { key in
            let value = values[key] ?? ""
            Button {
                rule = Rule(kind: kind, original: key, key: key, value: value, seconds: Int(value) ?? 90)
            } label: {
                LabeledContent(key.capitalized, value: value + (kind == .rest ? "s" : ""))
            }
            .swipeActions {
                Button("Delete", role: .destructive) { coordinator.updatePreferences { Self.remove(kind, key, from: &$0) } }
            }
        }
    }

    static func remove(_ kind: Rule.Kind, _ key: String, from prefs: inout WorkoutPreferences) {
        switch kind {
        case .alias: prefs.exerciseAliases?.removeValue(forKey: key)
        case .rest: prefs.exerciseRestSeconds?.removeValue(forKey: key)
        case .reminder: prefs.exerciseReminders?.removeValue(forKey: key)
        }
    }
}

private struct RuleEditor: View {
    let coordinator: WorkoutSessionCoordinator
    @State var draft: MemoryView.Rule
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let key = TrainingHistory.key(draft.key)
        let value = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                TextField(draft.kind == .alias ? "When I say…" : "Exercise", text: $draft.key)
                if draft.kind == .rest {
                    Stepper("Rest \(draft.seconds)s", value: $draft.seconds, in: 15...600, step: 15)
                } else {
                    TextField(draft.kind == .alias ? "Use this exercise" : "Remind me next time", text: $draft.value, axis: .vertical)
                }
            }
            .navigationTitle(draft.kind.rawValue)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        coordinator.updatePreferences { prefs in
                            MemoryView.remove(draft.kind, draft.original, from: &prefs)
                            switch draft.kind {
                            case .alias: prefs.exerciseAliases = (prefs.exerciseAliases ?? [:]).merging([key: value]) { _, new in new }
                            case .rest: prefs.exerciseRestSeconds = (prefs.exerciseRestSeconds ?? [:]).merging([key: draft.seconds]) { _, new in new }
                            case .reminder: prefs.exerciseReminders = (prefs.exerciseReminders ?? [:]).merging([key: value]) { _, new in new }
                            }
                        }
                        dismiss()
                    }
                    .disabled(!key.contains(where: \.isLetter) || key.count > 80 ||
                              (draft.kind != .rest && (value.isEmpty || value.count > (draft.kind == .alias ? 80 : 240))) ||
                              (draft.kind == .alias && !value.contains(where: \.isLetter)))
                }
            }
        }
    }
}

private struct NoteEditor: View {
    let coordinator: WorkoutSessionCoordinator
    @State var draft: CoachingNote
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Category", selection: $draft.category) {
                    ForEach(CoachingNote.Category.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                TextField("What should Atoll remember?", text: $draft.text, axis: .vertical).lineLimit(3...8)
            }
            .navigationTitle("Coaching memory")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        coordinator.updatePreferences { prefs in
                            var notes = prefs.coachingNotes ?? []
                            if let index = notes.firstIndex(where: { $0.id == draft.id }) { notes[index] = draft }
                            else { notes.append(draft) }
                            prefs.coachingNotes = notes
                        }
                        dismiss()
                    }
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.text.count > 512)
                }
            }
        }
    }
}

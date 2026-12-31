import Foundation
import Observation
import SwiftUI
import UIKit

/// Single application coordinator owning the deterministic `WorkoutSessionState` machine
/// and executing its side effects across BLE, Live Activity, local persistence, and Hevy sync.
@MainActor
@Observable
public final class WorkoutSessionCoordinator: WorkoutActionExecutor {
    // MARK: - Observable State

    public private(set) var sessionState: WorkoutSessionState = .idle
    public private(set) var preferences: WorkoutPreferences
    public private(set) var cachedRoutines: [WorkoutRoutine] = []
    public private(set) var cachedTemplates: [ExerciseTemplate] = []
    public private(set) var completedWorkouts: [CompletedWorkoutRecord] = []

    let voice = WorkoutVoice()
    let usage = WorkoutDiagnostics()
    let coachBrain = CoachBrainClient()
    public private(set) var budgetLedger: ProviderBudgetLedger = .empty()
    public private(set) var lastCoachError: String?
    private(set) var partialAnswer = ""
    private(set) var conversation: [CoachTurn] = []
    private(set) var isThinking = false
    private var reasoning: Task<String, Never>?
    private var latestTurn = UUID()
    private(set) var recoveredWorkout = false

    // BLE / Sensor UI state
    public private(set) var bluetoothStatus: BluetoothStatus = .unknown
    public private(set) var discoveredDevices: [DiscoveredHeartRateDevice] = []
    public private(set) var isScanning: Bool = false
    public private(set) var connectedDeviceName: String = "Fitbit Air"
    public private(set) var isDemoModeEnabled: Bool = false

    // Hevy sync UI state
    public private(set) var isRefreshingHevy: Bool = false
    public var alertMessage: String?

    public var hasSavedSensor: Bool {
        UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey) != nil
    }

    public var savedSensorName: String? {
        UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralNameKey)
    }

    public var isHevyConfigured: Bool {
        hevyService.isConfigured
    }

    public var unsyncedWorkouts: [CompletedWorkoutRecord] {
        completedWorkouts.filter { $0.syncState.needsUpload }
    }

    // MARK: - Dependencies

    private let bleManager: FitbitHeartRateManager
    private let liveActivityManager: WorkoutLiveActivityManager
    private let persistence: WorkoutPersistenceStore
    private let hevyService: HevySyncService
    private let keychain: KeychainStore

    private var restExpiryTask: Task<Void, Never>?
    private var hrStaleWatchdogTask: Task<Void, Never>?
    private var demoHRTask: Task<Void, Never>?
    private var observers: [WeakTelemetryObserver] = []

    private static let demoModeKey = "atoll.settings.demoMode"

    // MARK: - Initialization

    public init(
        bleManager: FitbitHeartRateManager = FitbitHeartRateManager(),
        liveActivityManager: WorkoutLiveActivityManager? = nil,
        persistence: WorkoutPersistenceStore = .shared,
        hevyService: HevySyncService? = nil,
        keychain: KeychainStore = .shared
    ) {
        self.bleManager = bleManager
        self.liveActivityManager = liveActivityManager ?? WorkoutLiveActivityManager()
        self.persistence = persistence
        self.keychain = keychain
        self.hevyService = hevyService ?? HevySyncService(persistence: persistence, keychain: keychain)

        self.preferences = .default
        self.cachedRoutines = persistence.loadRoutines()
        self.cachedTemplates = persistence.loadExerciseTemplates()
        self.isDemoModeEnabled = UserDefaults.standard.bool(forKey: Self.demoModeKey)

        if let saved = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralNameKey), !saved.isEmpty {
            self.connectedDeviceName = saved
        }

        WorkoutActionDispatcher.shared.executor = self
        self.liveActivityManager.observeVoice(voice)
        wireBLECallbacks()

        voice.onCommand = { [weak self] text, id in
            await self?.respond(to: text, id: id, spoken: true)
        }
        voice.onSpeechStartLatency = { [weak self] turnID, ttsMs in
            self?.recordTTSLatency(turnID: turnID, ms: ttsMs)
        }
        do {
            self.preferences = try persistence.database.preferences()
            configureVoice()
            self.completedWorkouts = try persistence.database.completed()
            self.budgetLedger = (try? persistence.database.usageLedger()) ?? .empty()
            if preferences.keepChat == true { self.conversation = try persistence.database.turns() }
        } catch {
            alertMessage = "Couldn’t read workout data. " + error.localizedDescription
            return
        }

        // Populate state synchronously before allowing a shortcut to start a new session.
        if let recovered = persistence.loadActiveSession() {
            recoveredWorkout = true
            sessionState = .active(recovered)
            voice.isWorkoutActive = true
            Task { @MainActor in
                guard self.sessionState.activeSession?.revision == recovered.revision else { return }
                _ = await self.dispatch(.restoreSession(recovered))
            }
        } else {
            // Ensure no orphaned Live Activity lingers when idle.
            Task { @MainActor in
                if !self.sessionState.isActive { await self.liveActivityManager.endAll() }
            }
        }
    }

    // MARK: - Extension Points

    public func addObserver(_ observer: WorkoutTelemetryObserver) {
        observers.removeAll { $0.value == nil }
        observers.append(WeakTelemetryObserver(value: observer))
    }

    // MARK: - WorkoutActionExecutor (Single Entry Point for UI, Intents, Voice AI)

    @discardableResult
    public func dispatch(_ action: WorkoutAction) async -> WorkoutToolSummary {
        do {
            let deadline = sessionState.activeSession?.strength?.phase.restEndsAt
            let result = try commit(.action(action))
            await execute(result.effects)
            if case .restTimerExpired = action, !result.effects.isEmpty,
               preferences.announceRest != false, !voice.isSpeaking,
               let end = deadline, abs(end.timeIntervalSinceNow) < 4, !isThinking, voice.transcript.isEmpty {
                voice.speak("Rest’s up.")
            }
            return result.state.toolSummary()
        } catch {
            alertMessage = error.localizedDescription
            return WorkoutToolSummary(stateKind: "save_failed")
        }
    }

    private func commit(_ operation: WorkoutOperation, id: UUID = UUID()) throws -> WorkoutTransition {
        let previous = sessionState
        let result = try persistence.database.execute(operation, id: id, state: previous,
                                                       preferences: preferences, history: completedWorkouts)
        guard !result.duplicate else { return result }
        if preferences != result.preferences {
            preferences = result.preferences
            configureVoice()
            if result.effects.isEmpty, let active = result.state.activeSession {
                liveActivityManager.update(session: active, preferences: preferences, force: true)
            }
        }
        if previous != result.state {
            sessionState = result.state
            if previous.isActive != result.state.isActive {
                voice.isWorkoutActive = result.state.isActive
                recoveredWorkout = false
                if !result.state.isActive {
                    reasoning?.cancel()
                    voice.stop(finalMessage: result.state.summaryRecord != nil ? result.reply ?? "Workout saved." : nil)
                } else if preferences.autoVoice == true && preferences.tapToSpeak == false && !voice.isEnabled && UIApplication.shared.applicationState == .active {
                    if case .action(.start) = operation { startVoiceForWorkout() }
                    if case .command(.start) = operation { startVoiceForWorkout() }
                }
            }
        }
        if let record = result.state.summaryRecord, result.requiresSave {
            completedWorkouts.removeAll { $0.id == record.id }
            completedWorkouts.insert(record, at: 0)
            if preferences.autoExtractMemories != false, record.kind == .strength {
                scheduleMemoryExtraction(for: record)
            }
        }
        if case let .action(action) = operation {
            for wrapper in observers {
                wrapper.value?.didTransition(from: previous, to: sessionState, via: action)
            }
        }
        return result
    }

    func deleteCompleted(_ id: UUID) throws {
        try persistence.database.deleteCompleted(id: id)
        completedWorkouts.removeAll { $0.id == id }
        if sessionState.summaryRecord?.id == id { sessionState = .idle }
        cancelReasoning()
    }

    func saveEditedWorkout(_ record: CompletedWorkoutRecord) throws {
        let saved = try persistence.database.edit(record)
        if let i = completedWorkouts.firstIndex(where: { $0.id == saved.id }) { completedWorkouts[i] = saved }
        if sessionState.summaryRecord?.id == saved.id { sessionState = .summary(saved) }
    }

    func addManualSet(_ set: LoggedSet) throws {
        guard let strength = sessionState.activeSession?.strength, strength.currentExercise?.exerciseTemplateID == set.exerciseTemplateID,
              strength.currentSetIndex == set.setIndex else { throw CoachError("The exercise changed. Reopen the set.") }
        let input = SetInput(weightKg: set.weightKg, kind: set.loadKind, reps: set.reps, partials: set.partials,
                             assisted: set.assisted, type: set.type, rir: set.rir, rpe: set.rpe, side: set.side,
                             seconds: set.seconds, metres: set.metres, note: set.note)
        let result = try commit(.command(.set(input)), id: set.id)
        if let session = result.state.activeSession {
            restExpiryTask?.cancel()
            if let end = session.strength?.phase.restEndsAt { scheduleRestExpiry(endsAt: end) }
            liveActivityManager.update(session: session, preferences: preferences, force: true)
        }
    }

    func saveActiveSet(_ set: LoggedSet) throws {
        let change = try commit(.editSet(set))
        if let session = change.state.activeSession {
            liveActivityManager.update(session: session, preferences: preferences, force: true)
        }
    }

    func resumeWorkout() { recoveredWorkout = false }

    private var externalStart = false

    private func startVoiceForWorkout() {
        guard !externalStart else { return }
        let id = sessionState.activeSession?.id
        Task {
            guard self.sessionState.activeSession?.id == id, UIApplication.shared.applicationState == .active else { return }
            await voice.start()
        }
    }

    func perform(_ command: CoachCommand) async {
        do {
            let result = try commit(.command(command))
            await execute(result.effects)
        } catch { alertMessage = error.localizedDescription }
    }

    private func configureVoice() {
        voice.tapToSpeak = preferences.tapToSpeak ?? true
        voice.requireWakePhrase = preferences.requireWakePhrase ?? false
        voice.voiceID = preferences.voiceID ?? ""
        voice.preferPhoneMic = preferences.preferPhoneMic == true
        voice.ttsEngine = preferences.ttsEngine ?? "phonon"
        voice.phononVoice = preferences.phononVoice ?? PhononVoiceSynthesizer.defaultVoicePreference
        voice.sttEngine = preferences.sttEngine ?? (keychain.openaiAPIKey != nil ? "openaiTranscribe" : "appleSpeech")
        voice.useSileroVAD = preferences.useSileroVAD ?? true
        voice.earconsEnabled = preferences.earconsEnabled ?? true
        voice.quietMode = preferences.quietMode ?? false
        voice.speechRate = preferences.speechRate ?? 1.08
        voice.openAITranscribeModel = preferences.openAITranscribeModel ?? "gpt-4o-transcribe"
        voice.openAITranscribeAPIKey = { [weak self] in self?.keychain.openaiAPIKey }
        voice.canUseOpenAITranscribe = { [weak self] in
            guard let self, self.keychain.openaiAPIKey != nil else { return false }
            return self.budgetLedger.canSpend(limitGBP: self.preferences.monthlyLimitGBP ?? 0, provider: "openai")
        }
        voice.onAudioTranscribed = { [weak self] model, durationSeconds in
            guard let self else { return }
            var next = self.budgetLedger
            _ = next.recordTranscription(model: model, durationSeconds: durationSeconds)
            self.budgetLedger = next
            try? self.persistence.database.saveUsageLedger(next)
        }
    }

    // MARK: - Cloud Coach Brain & Budget

    public var activeCoachProvider: String {
        preferences.coachProvider ?? CoachBrainProvider.local.rawValue
    }

    public func currentCoachAPIKey(for provider: String) -> String {
        switch CoachBrainProvider(rawValue: provider) ?? .local {
        case .gemini: return keychain.geminiAPIKey ?? ""
        case .openai: return keychain.openaiAPIKey ?? ""
        case .custom: return keychain.customCoachAPIKey ?? ""
        case .local: return ""
        }
    }

    public func saveCoachAPIKey(_ key: String, for provider: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch CoachBrainProvider(rawValue: provider) ?? .local {
            case .gemini: try keychain.saveGeminiAPIKey(trimmed)
            case .openai: try keychain.saveOpenAIAPIKey(trimmed)
            case .custom: try keychain.saveCustomCoachAPIKey(trimmed)
            case .local: break
            }
            if !trimmed.isEmpty {
                lastCoachError = nil
                if provider == CoachBrainProvider.openai.rawValue || provider == CoachBrainProvider.gemini.rawValue {
                    updatePreferences { prefs in
                        if (prefs.monthlyLimitGBP ?? 0) == 0 {
                            prefs.monthlyLimitGBP = 2
                        }
                        if provider == CoachBrainProvider.openai.rawValue && prefs.sttEngine == nil {
                            prefs.sttEngine = "openaiTranscribe"
                        }
                    }
                }
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public var isConfiguredForCloudCoach: Bool {
        guard let config = buildCoachBrainConfig() else { return false }
        switch config.provider {
        case .local: return false
        case .gemini, .openai: return config.apiKey?.isEmpty == false
        case .custom: return config.customBaseURL?.isEmpty == false
        }
    }

    public var coachProviderStatus: String {
        let provider = CoachBrainProvider(rawValue: activeCoachProvider) ?? .local
        let limit = preferences.monthlyLimitGBP ?? 0
        switch provider {
        case .local:
            return LocalCoach.available ? "On-device (Apple Intelligence)" : "On-device (Rules only)"
        case .gemini:
            if keychain.geminiAPIKey == nil { return "Gemini · needs API key" }
            if !budgetLedger.canSpend(limitGBP: limit, provider: provider.rawValue) {
                return "Gemini · monthly cap reached (local fallback)"
            }
            return "Gemini · \(defaultCoachModel(for: provider))"
        case .openai:
            if keychain.openaiAPIKey == nil { return "OpenAI · needs API key" }
            if !budgetLedger.canSpend(limitGBP: limit, provider: provider.rawValue) {
                return "OpenAI · monthly cap reached (local fallback)"
            }
            return "OpenAI · \(defaultCoachModel(for: provider))"
        case .custom:
            let base = preferences.customCoachEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return base.isEmpty ? "Custom · needs endpoint URL" : "Custom · \(defaultCoachModel(for: provider))"
        }
    }

    private func defaultCoachModel(for provider: CoachBrainProvider) -> String {
        if let configured = preferences.coachModel?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            return configured
        }
        switch provider {
        case .gemini: return "gemini-2.5-flash"
        case .openai: return "gpt-6-luna"
        case .custom: return "local-model"
        case .local: return "apple-on-device"
        }
    }

    private func buildCoachBrainConfig() -> CoachBrainConfig? {
        guard let provider = CoachBrainProvider(rawValue: activeCoachProvider), provider != .local else { return nil }
        let apiKey = currentCoachAPIKey(for: provider.rawValue)
        let baseURL = preferences.customCoachEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CoachBrainConfig(
            provider: provider,
            model: defaultCoachModel(for: provider),
            apiKey: apiKey.isEmpty ? nil : apiKey,
            customBaseURL: (baseURL?.isEmpty == false) ? baseURL : nil,
            defaultUnit: preferences.weightUnit
        )
    }

    private func recordLedgerUsage(_ used: CoachBrainUsage, provider: String, model: String) {
        var next = budgetLedger
        _ = next.record(
            provider: provider,
            model: model,
            inputTokens: used.inputTokens,
            cachedInputTokens: used.cachedInputTokens,
            outputTokens: used.outputTokens
        )
        budgetLedger = next
        try? persistence.database.saveUsageLedger(next)
    }

    private func scheduleMemoryExtraction(for record: CompletedWorkoutRecord) {
        guard let config = buildCoachBrainConfig(),
              isConfiguredForCloudCoach,
              budgetLedger.canSpend(limitGBP: preferences.monthlyLimitGBP ?? 0, provider: config.provider.rawValue) else {
            return
        }
        let turns = conversation.filter { $0.sessionID == record.id }
        let existingNotes = preferences.coachingNotes ?? []
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.coachBrain.extractPostWorkoutMemories(
                    record: record,
                    conversation: turns,
                    existingNotes: existingNotes,
                    config: config
                )
                self.recordLedgerUsage(result.usage, provider: config.provider.rawValue, model: config.model)
                guard !result.memories.isEmpty else { return }
                let merged = LongitudinalMemory.mergeExtractedMemories(
                    result.memories,
                    into: self.preferences.coachingNotes ?? []
                )
                if merged != (self.preferences.coachingNotes ?? []) {
                    self.updatePreferences { $0.coachingNotes = merged }
                }
            } catch {
                // Non-critical background enrichment; leave existing memories intact.
            }
        }
    }

    func cancelReasoning() {
        reasoning?.cancel()
        reasoning = nil
        isThinking = false
        partialAnswer = ""
        latestTurn = UUID()
    }

    func clearConversation() {
        cancelReasoning()
        do {
            try persistence.database.saveTurns([])
            conversation = []
        } catch { alertMessage = error.localizedDescription }
    }

    private func recordTTSLatency(turnID: UUID, ms: Int) {
        guard let idx = conversation.lastIndex(where: { $0.id == turnID }) else { return }
        conversation[idx].ttsMs = ms
        if preferences.keepChat == true {
            try? persistence.database.saveTurns(conversation)
        }
    }

    @discardableResult
    func respond(to text: String, id: UUID = UUID(), spoken: Bool = false) async -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !Task.isCancelled else { return nil }
        let sttMs = spoken ? voice.lastSTTLatencyMS : nil
        let strength = sessionState.activeSession?.strength
        let previous = conversation.last
        let isQuestion = LocalCoach.isQuestion(clean)
        let awaiting = previous?.sessionID == sessionState.activeSession?.id && strength != nil &&
            previous?.answer.lowercased().contains("which exercise") == true && !isQuestion &&
            abs(previous?.date.timeIntervalSinceNow ?? 999) < 60
        let command = WorkoutLanguage.parse(clean, active: sessionState.isActive, unit: preferences.weightUnit,
                                            currentExercise: strength?.currentExercise?.title,
                                            currentKind: strength?.pendingKind, awaitingExercise: awaiting)
        let isClarifyOnly: Bool = {
            if case .clarify = command { return true }
            return false
        }()
        let canUseCloudBrain: Bool = {
            guard let config = buildCoachBrainConfig(), isConfiguredForCloudCoach else { return false }
            return budgetLedger.canSpend(limitGBP: preferences.monthlyLimitGBP ?? 0, provider: config.provider.rawValue)
        }()
        let budgetBlocked: Bool = {
            guard let config = buildCoachBrainConfig(), isConfiguredForCloudCoach else { return false }
            return !budgetLedger.canSpend(limitGBP: preferences.monthlyLimitGBP ?? 0, provider: config.provider.rawValue)
        }()
        let isForeground = UIApplication.shared.applicationState == .active
        let normalizedClean = clean.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let isGreeting = ["hello", "hi", "hey", "hey there", "good morning", "good afternoon", "good evening", "how are you", "how's it going"].contains(normalizedClean)
        if spoken && !isForeground && command == nil && !isQuestion && !isGreeting && !canUseCloudBrain { return nil }
        cancelReasoning()
        latestTurn = id
        var reply: String
        var advisory = false
        var llmMs: Int? = nil
        var route: String? = nil
        let awaitingClarification = previous?.sessionID == sessionState.activeSession?.id &&
            previous?.answer.contains("?") == true &&
            abs(previous?.date.timeIntervalSinceNow ?? 999) < 60
        let isAlwaysFastControl: Bool = {
            switch command {
            case .finish, .skipRest, .noRest, .rest, .restRemaining, .undo, .deleteLast, .heartRate, .summary:
                return true
            default:
                return false
            }
        }()
        let useLocalFastPath = (command != nil && !isClarifyOnly) &&
            (isAlwaysFastControl || (!awaitingClarification && !(canUseCloudBrain && preferences.naturalCoachReplies == true)))
        let insights = TrainingInsights(state: sessionState, history: completedWorkouts, preferences: preferences)
        do {
            if command == .pauseVoice {
                voice.stop()
                reply = "Voice paused."
                route = "local"
                llmMs = 0
            } else if command == .stopSpeaking {
                return nil
            } else if let command, useLocalFastPath {
                // Tier 1 instant local fast-path (<5ms, £0) for crisp commands and always-fast controls
                let change = try commit(.command(command), id: id)
                guard !change.duplicate, let response = change.reply else { return nil }
                reply = response
                route = "local"
                llmMs = 0
                await execute(change.effects)
            } else if canUseCloudBrain, let config = buildCoachBrainConfig() {
                // Tier 2 smart tool-calling brain with longitudinal SQLite memory & ask-back safety
                advisory = isQuestion
                isThinking = true
                let context = LongitudinalMemory.buildContext(
                    userMessage: clean,
                    state: sessionState,
                    history: completedWorkouts,
                    preferences: preferences,
                    conversation: conversation,
                    includeRecentConversation: false
                )
                usage.record(.model)
                let llmStart = CFAbsoluteTimeGetCurrent()
                do {
                    let result = try await coachBrain.respond(
                        userMessage: clean,
                        context: context,
                        recentTurns: Array(conversation.suffix(8)),
                        config: config,
                        turnID: id,
                        preferReasoning: isQuestion,
                        isWorkoutActive: sessionState.isActive
                    ) { [weak self] toolCommand, toolCallID in
                        guard let self else { throw CoachError("Session unavailable.") }
                        let change = try self.commit(.command(toolCommand), id: toolCallID)
                        if change.duplicate { return "Already applied." }
                        await self.execute(change.effects)
                        return change.reply ?? "Done."
                    }
                    llmMs = max(0, Int(((CFAbsoluteTimeGetCurrent() - llmStart) * 1000).rounded()))
                    route = "cloud"
                    lastCoachError = nil
                    recordLedgerUsage(result.usage, provider: config.provider.rawValue, model: config.model)
                    guard latestTurn == id else { return nil }
                    isThinking = false
                    partialAnswer = ""
                    reply = result.text
                    if result.executedTools > 0 { advisory = false }
                } catch {
                    llmMs = max(0, Int(((CFAbsoluteTimeGetCurrent() - llmStart) * 1000).rounded()))
                    guard latestTurn == id else { return nil }
                    lastCoachError = error.localizedDescription
                    isThinking = false
                    partialAnswer = ""
                    // Fallback to deterministic Tier-1 execution first when the utterance parses cleanly.
                    if let command, !isClarifyOnly {
                        let change = try commit(.command(command), id: id)
                        guard !change.duplicate, let response = change.reply else { return nil }
                        reply = response
                        route = "local_fallback"
                        await execute(change.effects)
                    } else if let factual = insights.answer(clean) {
                        reply = factual
                        route = "local_fallback"
                    } else if case .clarify(let question) = command {
                        reply = question
                    } else if isQuestion, preferences.useLocalCoach != false, LocalCoach.available {
                        let prompt = LocalCoach.prompt(question: clean, state: sessionState, history: completedWorkouts,
                                                       preferences: preferences, previous: conversation)
                        reply = await LocalCoach.answer(prompt) { [weak self] partial in
                            guard let self, self.latestTurn == id, !Task.isCancelled else { return }
                            self.partialAnswer = partial
                        }
                    } else if let coachError = error as? CoachBrainError {
                        let label = config.provider == .openai ? "OpenAI" : (config.provider == .gemini ? "Gemini" : "coach")
                        reply = "Couldn’t reach \(label) (\(coachError.localizedDescription)). Local commands still work."
                    } else {
                        reply = insights.suggestion(for: clean) ?? "Couldn’t reach the coach right now. Local commands still work — try “70 for twelve” or “Summary”."
                    }
                }
            } else if (command == nil && isQuestion) || (command == .history && strength?.currentExercise == nil),
                      let factual = insights.answer(clean) {
                reply = factual
            } else if case .clarify(let message) = command {
                reply = message
            } else if isGreeting {
                if let current = strength?.currentExercise?.title {
                    reply = "Hey! You’re on \(current) — ready for your next set."
                } else if sessionState.isActive {
                    reply = "Hey! Workout’s running — tell me which exercise we’re doing."
                } else {
                    reply = "Hey! Ready when you are — tell me what we’re training."
                }
            } else if isQuestion || (spoken && isForeground) {
                advisory = true
                let enabled = preferences.useLocalCoach != false
                if budgetBlocked {
                    reply = insights.suggestion(for: clean)
                        ?? "Monthly AI budget limit (\(preferences.monthlyLimitGBP ?? 0) GBP) reached — running locally. Raise the limit in Settings to resume cloud coaching."
                } else if enabled && LocalCoach.available {
                    isThinking = true
                    let prompt = LocalCoach.prompt(question: clean, state: sessionState, history: completedWorkouts,
                                                   preferences: preferences, previous: conversation)
                    usage.record(.model)
                    let task = Task {
                        await LocalCoach.answer(prompt) { [weak self] partial in
                            guard let self, self.latestTurn == id, !Task.isCancelled else { return }
                            self.partialAnswer = partial
                        }
                    }
                    reasoning = task
                    reply = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
                    guard latestTurn == id else { return nil }
                    isThinking = false
                    partialAnswer = ""
                    reasoning = nil
                    guard !Task.isCancelled, !task.isCancelled else { return nil }
                } else if let suggestion = insights.suggestion(for: clean) {
                    reply = suggestion
                } else if spoken && isForeground {
                    reply = "I heard “\(clean)”. Try an exercise or set like “70 for 12”, or connect OpenAI in Settings for open conversation."
                } else {
                    reply = enabled
                        ? "Apple Intelligence is unavailable. I can still compare workouts, check records and suggest a starting exercise."
                        : "AI coaching is off. Ask about recent work, records or rest, or enable it in Settings."
                }
            } else {
                reply = "I didn’t catch that. Try “Switch to cable rows” or “70 for twelve”."
            }
        } catch let issue as CoachError {
            reply = issue.localizedDescription
        } catch {
            reply = "I couldn’t save that. Check local storage and try again."
        }
        guard latestTurn == id else { return nil }
        usage.record(spoken ? .speech : .text)
        let turn = CoachTurn(id: id, sessionID: sessionState.activeSession?.id ?? sessionState.summaryRecord?.id,
                             question: String(clean.prefix(512)), answer: reply, advisory: advisory,
                             sttMs: sttMs, llmMs: llmMs, ttsMs: nil, route: route)
        conversation = Array((conversation + [turn]).suffix(60))
        if preferences.keepChat == true {
            do { try persistence.database.saveTurns(conversation) }
            catch { alertMessage = "Couldn’t save the conversation. " + error.localizedDescription }
        }
        if spoken && advisory && preferences.quietMode == true { return nil }
        return reply.replacingOccurrences(of: "×", with: "for")
                    .replacingOccurrences(of: " kg", with: " kilos")
                    .replacingOccurrences(of: " lb", with: " pounds")
    }

    public func currentToolSummary() -> WorkoutToolSummary {
        sessionState.toolSummary()
    }

    // MARK: - Scene Lifecycle & Deep Links

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        guard phase == .active else { return }

        // If launched from Control Centre / App Shortcut before coordinator attached
        if let pendingStart = WorkoutActionDispatcher.shared.consumePendingStartRequest() {
            Task { _ = await dispatch(.start(pendingStart)) }
            return
        }

        Task { await reconcileWorkout() }

        // Retry any unsynced Hevy workouts quietly when idle and configured
        if case .idle = sessionState, isHevyConfigured, !unsyncedWorkouts.isEmpty {
            Task { await retryUnsyncedWorkouts() }
        }
    }

    private func reconcileWorkout() async {
        do {
            let disk = try persistence.database.active()
            if let disk {
                if disk.id != sessionState.activeSession?.id || disk.revision != sessionState.activeSession?.revision {
                    _ = await dispatch(.restoreSession(disk))
                    return
                }
                if let deadline = disk.strength?.phase.restEndsAt, deadline <= .now {
                    _ = await dispatch(.restTimerExpired)
                }
                if let current = sessionState.activeSession {
                    await liveActivityManager.start(session: current, preferences: preferences, deviceName: connectedDeviceName)
                }
            } else if let prior = sessionState.activeSession {
                completedWorkouts = try persistence.database.completed()
                let finished = completedWorkouts.first { $0.id == prior.id }
                sessionState = finished.map(WorkoutSessionState.summary) ?? .idle
                voice.isWorkoutActive = false
                voice.stop()
                cancelReasoning()
                recoveredWorkout = false
                await execute([.cancelRestExpiry, .disconnectSensor, .endLiveActivity])
            }
        } catch { alertMessage = error.localizedDescription }
    }

    public func handleDeepLink(_ url: URL) {
        guard url.scheme == "atoll" else { return }
        switch url.host {
        case "start":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let mode = comps?.queryItems?.first(where: { $0.name == "mode" })?.value ?? "strength"
            let request: WorkoutStartRequest
            switch mode {
            case "run": request = .run()
            case "cardio": request = .cardio()
            default: request = .quickStrength()
            }
            Task {
                // External URLs must never turn the microphone on.
                externalStart = true
                defer { externalStart = false }
                _ = await dispatch(.start(request))
            }
        default:
            break
        }
    }

    // MARK: - Preferences & Settings

    public func updatePreferences(_ mutate: (inout WorkoutPreferences) -> Void) {
        var updated = preferences
        mutate(&updated)
        do {
            if let active = try persistence.database.saveSettings(updated, replacing: preferences, session: sessionState.activeSession),
               active.revision != sessionState.activeSession?.revision {
                sessionState = .active(active)
            }
            if preferences.keepChat == true && updated.keepChat != true {
                cancelReasoning()
                conversation = []
            }
            if updated.useLocalCoach == false { cancelReasoning() }
            preferences = updated
            configureVoice()
        } catch {
            alertMessage = error.localizedDescription
            return
        }
        UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake && sessionState.isActive
        if case .active(let session) = sessionState {
            liveActivityManager.update(session: session, preferences: preferences, force: true)
        }
    }

    public func setDemoMode(_ enabled: Bool) {
        isDemoModeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.demoModeKey)
        if sessionState.isActive {
            if enabled {
                bleManager.disconnect()
                startDemoHRStream()
            } else {
                stopDemoHRStream()
                bleManager.connectForSession()
            }
        }
    }

    // MARK: - Sensor Pairing (No 24/7 monitoring — only saves or connects during active session)

    public func startScanning() {
        isScanning = true
        bleManager.startScanning()
    }

    public func stopScanning() {
        isScanning = false
        bleManager.stopScanning()
    }

    public func selectSensor(_ device: DiscoveredHeartRateDevice) {
        isScanning = false
        bleManager.stopScanning()
        connectedDeviceName = device.name
        UserDefaults.standard.set(device.id.uuidString, forKey: FitbitBLEConstants.lastPeripheralUUIDKey)
        UserDefaults.standard.set(device.name, forKey: FitbitBLEConstants.lastPeripheralNameKey)

        // Only connect immediately if a workout session is currently active.
        if sessionState.isActive && !isDemoModeEnabled {
            bleManager.connect(deviceID: device.id)
        }
    }

    public func forgetSavedSensor() {
        bleManager.disconnect()
        bleManager.forgetSavedDevice()
        connectedDeviceName = "Fitbit Air"
    }

    // MARK: - Hevy Integration

    public func currentHevyAPIKey() -> String {
        keychain.hevyAPIKey ?? ""
    }

    public func saveHevyAPIKey(_ key: String) {
        do {
            try keychain.saveHevyAPIKey(key)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public func refreshHevyLibrary() async {
        guard !isRefreshingHevy else { return }
        isRefreshingHevy = true
        defer { isRefreshingHevy = false }

        do {
            let routines = try await hevyService.refreshLibrary(defaultRestSeconds: preferences.defaultRestSeconds)
            cachedRoutines = routines
            cachedTemplates = hevyService.cachedTemplates()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public func retryUnsyncedWorkouts() async {
        await hevyService.retryUnsyncedWorkouts { [weak self] workoutID, syncState in
            guard let self else { return }
            self.completedWorkouts = self.persistence.loadCompletedWorkouts()
            Task { _ = await self.dispatch(.markSyncState(workoutID: workoutID, state: syncState)) }
        }
        completedWorkouts = persistence.loadCompletedWorkouts()
    }

    public func retryUpload(workoutID: UUID) async {
        guard let record = completedWorkouts.first(where: { $0.id == workoutID }) else { return }
        _ = await hevyService.uploadWorkout(record) { [weak self] id, syncState in
            guard let self else { return }
            self.completedWorkouts = self.persistence.loadCompletedWorkouts()
            Task { _ = await self.dispatch(.markSyncState(workoutID: id, state: syncState)) }
        }
        completedWorkouts = persistence.loadCompletedWorkouts()
    }

    // MARK: - Side Effect Execution

    private func execute(_ effects: [WorkoutSideEffect]) async {
        for effect in effects {
            switch effect {
            case .connectSensor:
                UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake
                startHRStaleWatchdog()
                if isDemoModeEnabled {
                    startDemoHRStream()
                } else {
                    bleManager.connectForSession()
                }

            case .disconnectSensor:
                UIApplication.shared.isIdleTimerDisabled = false
                stopHRStaleWatchdog()
                stopDemoHRStream()
                bleManager.disconnect()

            case .startLiveActivity:
                if case .active(let session) = sessionState {
                    await liveActivityManager.start(
                        session: session,
                        preferences: preferences,
                        deviceName: connectedDeviceName
                    )
                }

            case .updateLiveActivity(let force):
                if case .active(let session) = sessionState {
                    liveActivityManager.update(
                        session: session,
                        preferences: preferences,
                        force: force
                    )
                }

            case .endLiveActivity:
                await liveActivityManager.endAll(dismissalPolicy: .immediate)

            case .persistActiveSession, .clearActiveSession, .persistCompletedWorkout:
                break // Already committed in the database before observable changes.

            case .enqueueHevyUpload(let record):
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.hevyService.uploadWorkout(record) { [weak self] id, syncState in
                        guard let self else { return }
                        self.completedWorkouts = self.persistence.loadCompletedWorkouts()
                        Task { _ = await self.dispatch(.markSyncState(workoutID: id, state: syncState)) }
                    }
                    self.completedWorkouts = self.persistence.loadCompletedWorkouts()
                }

            case .scheduleRestExpiry(let endsAt):
                scheduleRestExpiry(endsAt: endsAt)

            case .cancelRestExpiry:
                restExpiryTask?.cancel()
                restExpiryTask = nil
            }
        }
    }

    // MARK: - Watchdogs & Timers

    private func scheduleRestExpiry(endsAt: Date) {
        restExpiryTask?.cancel()
        let delay = max(0, endsAt.timeIntervalSinceNow)
        restExpiryTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self else { return }
            _ = await self.dispatch(.restTimerExpired)
        }
    }

    private func startHRStaleWatchdog() {
        hrStaleWatchdogTask?.cancel()
        hrStaleWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, case .active(let session) = self.sessionState else { continue }
                if !self.isDemoModeEnabled,
                   session.hrConnectionState == .connected,
                   let lastSample = session.lastHRSampleAt,
                   Date().timeIntervalSince(lastSample) >= 12.0 {
                    _ = await self.dispatch(.sensorStaleDetected)
                }
            }
        }
    }

    private func stopHRStaleWatchdog() {
        hrStaleWatchdogTask?.cancel()
        hrStaleWatchdogTask = nil
    }

    private func startDemoHRStream() {
        stopDemoHRStream()
        connectedDeviceName = "Fitbit Air (Demo)"
        Task { _ = await dispatch(.connectionStateChanged(.connected)) }
        demoHRTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                let wave = sin(Double(tick) * 0.16)
                let jitter = Int.random(in: -2...2)
                let bpm = max(68, min(182, 132 + Int(wave * 32.0) + jitter))
                let sample = HeartRateMeasurement(bpm: bpm, sensorContact: .detected, timestamp: Date())
                _ = await self.dispatch(.heartRateUpdated(sample))
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func stopDemoHRStream() {
        demoHRTask?.cancel()
        demoHRTask = nil
    }

    // MARK: - BLE Callbacks (Strictly Session-Scoped)

    private func wireBLECallbacks() {
        bleManager.onBluetoothStatusChange = { [weak self] status in
            self?.bluetoothStatus = status
        }

        bleManager.onDiscoveredDevicesChange = { [weak self] devices in
            self?.discoveredDevices = devices
        }

        bleManager.onConnectionStateChange = { [weak self] state, deviceName in
            guard let self else { return }
            if let deviceName, !deviceName.isEmpty {
                self.connectedDeviceName = deviceName
            }
            guard self.sessionState.isActive else { return }
            Task { _ = await self.dispatch(.connectionStateChanged(state)) }
        }

        bleManager.onMeasurement = { [weak self] measurement in
            guard let self, self.sessionState.isActive else { return }
            Task { _ = await self.dispatch(.heartRateUpdated(measurement)) }
        }

        bleManager.onBatteryLevel = { [weak self] level in
            guard let self, self.sessionState.isActive else { return }
            Task { _ = await self.dispatch(.batteryLevelUpdated(level)) }
        }

        bleManager.onError = { [weak self] message in
            self?.alertMessage = message
        }
    }
}

private struct WeakTelemetryObserver {
    weak var value: WorkoutTelemetryObserver?
}

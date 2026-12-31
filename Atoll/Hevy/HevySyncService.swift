import Foundation

/// Cache-first Hevy sync & idempotent workout upload service.
/// Prevents duplicate uploads via in-flight tracking and persisted `HevySyncState`.
@MainActor
public final class HevySyncService {
    private let apiClient: HevyAPIClient
    private let persistence: WorkoutPersistenceStore
    private let keychain: KeychainStore

    private var inFlightUploadIDs: Set<UUID> = []

    public init(
        apiClient: HevyAPIClient = HevyAPIClient(),
        persistence: WorkoutPersistenceStore = .shared,
        keychain: KeychainStore = .shared
    ) {
        self.apiClient = apiClient
        self.persistence = persistence
        self.keychain = keychain
    }

    public var isConfigured: Bool {
        keychain.hevyAPIKey != nil
    }

    /// Loads cached routines immediately for zero-latency offline startup.
    public func cachedRoutines() -> [WorkoutRoutine] {
        persistence.loadRoutines()
    }

    public func cachedTemplates() -> [ExerciseTemplate] {
        persistence.loadExerciseTemplates()
    }

    /// Refreshes Hevy exercise templates, routines, and previous set performance,
    /// caching all results locally for offline use.
    public func refreshLibrary(defaultRestSeconds: Int = 90) async throws -> [WorkoutRoutine] {
        guard let apiKey = keychain.hevyAPIKey else {
            throw HevyAPIError.missingAPIKey
        }

        // 1. Fetch routines and exercise templates (fall back to cached templates if template fetch fails)
        async let routinesTask = apiClient.fetchAllRoutines(apiKey: apiKey)
        async let templatesTask: [ExerciseTemplate] = {
            if let dtos = try? await apiClient.fetchAllExerciseTemplates(apiKey: apiKey) {
                let domain = dtos.map { $0.toDomain() }
                persistence.saveExerciseTemplates(domain)
                return domain
            }
            return persistence.loadExerciseTemplates()
        }()

        let routineDTOs = try await routinesTask
        let templates = await templatesTask
        let templatesByID = Dictionary(uniqueKeysWithValues: templates.map { ($0.id, $0) })

        // 2. Fetch previous performance for unique exercise templates referenced in routines
        var historyCache = persistence.loadExerciseHistory()
        let uniqueTemplateIDs = Set(routineDTOs.flatMap { $0.exercises.map(\.exerciseTemplateID) })

        await withTaskGroup(of: (String, [PreviousSetPerformance]?).self) { group in
            for templateID in uniqueTemplateIDs {
                group.addTask { [apiClient] in
                    let perf = try? await apiClient.fetchLatestPerformance(
                        exerciseTemplateID: templateID,
                        apiKey: apiKey
                    )
                    return (templateID, perf)
                }
            }

            for await (templateID, perf) in group {
                if let perf, !perf.isEmpty {
                    historyCache[templateID] = perf
                }
            }
        }
        persistence.saveExerciseHistory(historyCache)

        // 3. Map to domain routines and cache
        let routines = routineDTOs.map {
            $0.toDomain(
                templatesByID: templatesByID,
                previousByTemplateID: historyCache,
                defaultRestSeconds: defaultRestSeconds
            )
        }
        persistence.saveRoutines(routines)
        return routines
    }

    /// Idempotently uploads a single completed strength workout to Hevy.
    /// Guarantees no duplicate upload if already synced or currently in flight.
    public func uploadWorkout(
        _ record: CompletedWorkoutRecord,
        onStateChange: (@MainActor (UUID, HevySyncState) -> Void)? = nil
    ) async -> HevySyncState {
        // Guard against duplicate uploads
        if record.syncState.isSynced {
            return record.syncState
        }
        guard record.kind == .strength, !record.loggedSets.isEmpty else {
            return .notApplicable
        }
        guard !inFlightUploadIDs.contains(record.id) else {
            return .uploading
        }

        // Re-check persisted state in case another caller already synced it
        if let stored = persistence.loadCompletedWorkouts().first(where: { $0.id == record.id }),
           stored.syncState.isSynced {
            onStateChange?(record.id, stored.syncState)
            return stored.syncState
        }

        guard let apiKey = keychain.hevyAPIKey else {
            let attempts = previousAttempts(from: record.syncState) + 1
            let failed = HevySyncState.failed(reason: HevyAPIError.missingAPIKey.localizedDescription, attempts: attempts)
            _ = persistence.updateWorkoutSyncState(workoutID: record.id, state: failed)
            onStateChange?(record.id, failed)
            return failed
        }

        inFlightUploadIDs.insert(record.id)
        defer { inFlightUploadIDs.remove(record.id) }

        _ = persistence.updateWorkoutSyncState(workoutID: record.id, state: .uploading)
        onStateChange?(record.id, .uploading)

        let payload = record.toHevyPostRequest()
        do {
            let hevyID = try await apiClient.createWorkout(payload, apiKey: apiKey)
            let synced = HevySyncState.synced(hevyWorkoutID: hevyID, syncedAt: Date())
            _ = persistence.updateWorkoutSyncState(workoutID: record.id, state: synced)
            onStateChange?(record.id, synced)
            return synced
        } catch {
            let attempts = previousAttempts(from: record.syncState) + 1
            let failed = HevySyncState.failed(reason: error.localizedDescription, attempts: attempts)
            _ = persistence.updateWorkoutSyncState(workoutID: record.id, state: failed)
            onStateChange?(record.id, failed)
            return failed
        }
    }

    /// Retries all locally retained unsynced strength workouts sequentially.
    public func retryUnsyncedWorkouts(
        onStateChange: (@MainActor (UUID, HevySyncState) -> Void)? = nil
    ) async {
        let pending = persistence.unsyncedWorkouts()
        for record in pending {
            _ = await uploadWorkout(record, onStateChange: onStateChange)
        }
    }

    private func previousAttempts(from state: HevySyncState) -> Int {
        if case .failed(_, let attempts) = state {
            return attempts
        }
        return 0
    }
}

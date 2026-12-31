import Foundation

/// SQLite owns training data. The older files below are disposable routine caches.
/// Uses an App Group container when provisioned, automatically falling back to Application Support.
public final class WorkoutPersistenceStore: @unchecked Sendable {
    public static let appGroupIdentifier = "group.com.mehmet.atoll"
    public static let shared: WorkoutPersistenceStore = {
        #if DEBUG && targetEnvironment(simulator)
        // XCTest relaunches use the same isolated store, never the developer’s workouts.
        if let key = ProcessInfo.processInfo.environment["ATOLL_TEST_STORE"], let id = UUID(uuidString: key) {
            return WorkoutPersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString))
        }
        #endif
        return WorkoutPersistenceStore()
    }()

    public let database: WorkoutDatabase
    private let baseDirectory: URL
    private let queue = DispatchQueue(label: "com.atoll.persistence", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL? = nil) {
        if let directory {
            self.baseDirectory = directory
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) {
            self.baseDirectory = groupURL.appendingPathComponent("AtollData", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("AtollData", isDirectory: true)
        }

        self.database = WorkoutDatabase(directory: baseDirectory)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func loadActiveSession() -> ActiveWorkoutSession? {
        try? database.active()
    }

    public func loadCompletedWorkouts() -> [CompletedWorkoutRecord] {
        (try? database.completed()) ?? []
    }

    public func updateWorkoutSyncState(workoutID: UUID, state: HevySyncState) -> CompletedWorkoutRecord? {
        try? database.setSyncState(state, id: workoutID)
    }

    public func loadPreferences() -> WorkoutPreferences {
        (try? database.preferences()) ?? .default
    }

    public func unsyncedWorkouts() -> [CompletedWorkoutRecord] {
        loadCompletedWorkouts().filter { $0.syncState.needsUpload }
    }

    // MARK: - Hevy Offline Cache

    public func saveRoutines(_ routines: [WorkoutRoutine]) {
        write(routines, filename: "hevy_routines_cache.json")
    }

    public func loadRoutines() -> [WorkoutRoutine] {
        read([WorkoutRoutine].self, filename: "hevy_routines_cache.json") ?? []
    }

    public func saveExerciseTemplates(_ templates: [ExerciseTemplate]) {
        write(templates, filename: "hevy_templates_cache.json")
    }

    public func loadExerciseTemplates() -> [ExerciseTemplate] {
        read([ExerciseTemplate].self, filename: "hevy_templates_cache.json") ?? []
    }

    public func saveExerciseHistory(_ history: [String: [PreviousSetPerformance]]) {
        write(history, filename: "hevy_history_cache.json")
    }

    public func loadExerciseHistory() -> [String: [PreviousSetPerformance]] {
        read([String: [PreviousSetPerformance]].self, filename: "hevy_history_cache.json") ?? [:]
    }

    // MARK: - File I/O Helpers

    private func fileURL(for filename: String) -> URL {
        baseDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    private func write<T: Encodable>(_ value: T, filename: String) {
        queue.sync {
            writeUnlocked(value, filename: filename)
        }
    }

    private func writeUnlocked<T: Encodable>(_ value: T, filename: String) {
        do {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            let data = try encoder.encode(value)
            try data.write(to: fileURL(for: filename), options: [.atomic])
        } catch {
            // Silently ignore transient disk write errors; caller retains in-memory state.
        }
    }

    private func read<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        queue.sync {
            readUnlocked(type, filename: filename)
        }
    }

    private func readUnlocked<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        let url = fileURL(for: filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }
}

import Foundation
import SQLite3

/// One row per completed workout, plus the current session, preferences and
/// request receipts. SQLite serializes the app and cold Live Activity intents.
/// Storing Codable payloads keeps old local records and optional fields readable.
public final class WorkoutDatabase: @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(directory: URL) {
        self.directory = directory
    }

    deinit { sqlite3_close(db) }

    public func active() throws -> ActiveWorkoutSession? {
        try locked { try get("active") }
    }

    public func completed() throws -> [CompletedWorkoutRecord] {
        try locked {
            var result: [CompletedWorkoutRecord] = []
            let query = try statement("SELECT value FROM records WHERE key LIKE 'workout:%'")
            defer { sqlite3_finalize(query) }
            while try step(query) == SQLITE_ROW { result.append(try decode(query)) }
            return result.sorted { $0.endedAt > $1.endedAt }
        }
    }

    public func turns() throws -> [CoachTurn] {
        try locked { try get("conversation") ?? [] }
    }

    public func saveTurns(_ turns: [CoachTurn]) throws {
        try locked { try put(turns, "conversation") }
    }

    public func usageLedger() throws -> ProviderBudgetLedger {
        try locked { try get("usage_ledger") ?? .empty() }
    }

    public func saveUsageLedger(_ ledger: ProviderBudgetLedger) throws {
        try locked { try put(ledger, "usage_ledger") }
    }

    public func preferences() throws -> WorkoutPreferences {
        try locked { try get("preferences") ?? .default }
    }

    public func save(_ preferences: WorkoutPreferences) throws {
        try locked {
            try transaction {
                try put(preferences, "preferences")
                if preferences.keepChat != true { try sql("DELETE FROM records WHERE key='conversation'") }
            }
        }
    }

    /// Preference changes from Settings and any affected rest defaults form
    /// one transaction. Preserve current telemetry and the running deadline.
    func saveSettings(_ updated: WorkoutPreferences, replacing previous: WorkoutPreferences,
                      session: ActiveWorkoutSession?) throws -> ActiveWorkoutSession? {
        try locked {
            try transaction {
                let stored: WorkoutPreferences = try get("preferences") ?? .default
                guard stored == previous else { throw CoachError("Preferences changed. Try again.") }
                var next = session
                if var active = session, var strength = active.strength,
                   previous.defaultRestSeconds != updated.defaultRestSeconds ||
                   previous.heavyCompoundRestSeconds != updated.heavyCompoundRestSeconds ||
                   previous.exerciseRestSeconds != updated.exerciseRestSeconds {
                    let disk: ActiveWorkoutSession? = try get("active")
                    guard disk?.id == active.id, disk?.revision == active.revision else {
                        throw CoachError("The workout changed. Try again.")
                    }
                    strength.applyRestPreferences(updated)
                    active.strength = strength
                    active.revision = UUID()
                    try put(active, "active")
                    next = active
                }
                try put(updated, "preferences")
                if updated.keepChat != true { try sql("DELETE FROM records WHERE key='conversation'") }
                return next
            }
        }
    }

    /// Delete only the chosen completed workout. Keep request receipts so that
    /// a late finish retry cannot recreate it.
    public func deleteCompleted(id: UUID) throws {
        try locked {
            let query = try statement("DELETE FROM records WHERE key=?")
            defer { sqlite3_finalize(query) }
            guard sqlite3_bind_text(query, 1, "workout:" + id.uuidString, -1, transient) == SQLITE_OK else { throw storageError }
            _ = try step(query)
        }
    }

    public func edit(_ record: CompletedWorkoutRecord) throws -> CompletedWorkoutRecord {
        try locked {
            try transaction {
                let key = "workout:" + record.id.uuidString
                guard let old: CompletedWorkoutRecord = try get(key) else { throw CoachError("Workout no longer available.") }
                var updated = try TrainingHistory.edited(record)
                updated.syncState = old.syncState
                try put(updated, key)
                return updated
            }
        }
    }

    public func setSyncState(_ state: HevySyncState, id: UUID) throws -> CompletedWorkoutRecord? {
        try locked {
            try transaction {
                let key = "workout:" + id.uuidString
                guard var record: CompletedWorkoutRecord = try get(key) else { return nil }
                record.syncState = state
                try put(record, key)
                return record
            }
        }
    }

    /// A request ID belongs to a single user turn. Retrying an old ID never
    /// replaces the caller's current state or emits a second acknowledgement.
    public func execute(_ operation: WorkoutOperation, id: UUID = UUID(), state: WorkoutSessionState,
                        preferences: WorkoutPreferences, history: [CompletedWorkoutRecord],
                        now: Date = Date()) throws -> WorkoutTransition {
        switch operation {
        case .action(.heartRateUpdated), .action(.connectionStateChanged), .action(.sensorStaleDetected),
             .action(.batteryLevelUpdated), .action(.markSyncState), .action(.dismissSummary):
            return try .prepare(operation, state: state, preferences: preferences, history: history, now: now)
        default: break
        }
        return try locked {
            try transaction {
                let receipt = "request:" + id.uuidString
                if let _: Bool = try get(receipt) {
                    return WorkoutTransition(state: state, preferences: preferences, duplicate: true)
                }
                let candidate = try WorkoutTransition.prepare(operation, state: state, preferences: preferences,
                                                              history: history, now: now)
                if candidate.requiresSave {
                    let expected: ActiveWorkoutSession?
                    if case .action(.restoreSession(let restored)) = operation {
                        expected = restored
                    } else {
                        expected = state.activeSession
                    }
                    let disk: ActiveWorkoutSession? = try get("active")
                    guard disk?.id == expected?.id, disk?.revision == expected?.revision else {
                        throw CoachError("The workout changed. Reopen it and try again.")
                    }
                    if let active = candidate.state.activeSession {
                        try put(active, "active")
                    } else {
                        if let record = candidate.state.summaryRecord {
                            try put(record, "workout:" + record.id.uuidString)
                        }
                        try sql("DELETE FROM records WHERE key='active'")
                    }
                }
                if candidate.preferences != preferences {
                    let stored: WorkoutPreferences = try get("preferences") ?? .default
                    guard stored == preferences else { throw CoachError("Preferences changed. Reopen settings and try again.") }
                    try put(candidate.preferences, "preferences")
                }
                // Even a successful no-op (e.g. setting the existing unit) belongs to
                // this turn. A delayed retry must not revert a subsequent change.
                if case .command = operation { try put(true, receipt) }
                else if candidate.requiresSave { try put(true, receipt) }
                return candidate
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if db == nil { try open() }
        return try body()
    }

    private func open() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let file = directory.appendingPathComponent("training.sqlite")
            guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw storageError }
            sqlite3_busy_timeout(db, 1000)
            try sql("CREATE TABLE IF NOT EXISTS records (key TEXT PRIMARY KEY, value BLOB NOT NULL)")
            try transaction {
                if let _: Bool = try get("import-V1") { return }
                let legacy = JSONDecoder()
                legacy.dateDecodingStrategy = .iso8601
                func read<T: Decodable>(_ filename: String) throws -> T? {
                    let url = directory.appendingPathComponent(filename)
                    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                    return try legacy.decode(T.self, from: Data(contentsOf: url))
                }
                let records: [CompletedWorkoutRecord] = try read("completed_workouts.json") ?? []
                for record in records { try put(record, "workout:" + record.id.uuidString) }
                if let active: ActiveWorkoutSession = try read("active_session.json"),
                   !records.contains(where: { $0.id == active.id }) {
                    try put(active, "active")
                }
                if let preferences: WorkoutPreferences = try read("preferences.json") { try put(preferences, "preferences") }
                try put(true, "import-V1")
            }
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try sql("BEGIN IMMEDIATE")
        do {
            let output = try body()
            try sql("COMMIT")
            return output
        } catch {
            try? sql("ROLLBACK")
            throw error
        }
    }

    private var storageError: CoachError {
        CoachError("Local storage failed. Check available space and unlock the phone before retrying.")
    }

    private func sql(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw storageError }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var result: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else { throw storageError }
        return result
    }

    private func step(_ query: OpaquePointer) throws -> Int32 {
        let status = sqlite3_step(query)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw storageError }
        return status
    }

    private func decode<T: Decodable>(_ query: OpaquePointer) throws -> T {
        guard let bytes = sqlite3_column_blob(query, 0) else { throw storageError }
        return try decoder.decode(T.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0))))
    }

    private func get<T: Decodable>(_ key: String) throws -> T? {
        let query = try statement("SELECT value FROM records WHERE key=?")
        defer { sqlite3_finalize(query) }
        guard sqlite3_bind_text(query, 1, key, -1, transient) == SQLITE_OK else { throw storageError }
        guard try step(query) == SQLITE_ROW else { return nil }
        return try decode(query)
    }

    private func put<T: Encodable>(_ value: T, _ key: String) throws {
        let query = try statement("INSERT OR REPLACE INTO records(key,value) VALUES(?,?)")
        defer { sqlite3_finalize(query) }
        let data = try encoder.encode(value)
        let status = data.withUnsafeBytes { bytes in
            sqlite3_bind_blob(query, 2, bytes.baseAddress, Int32(bytes.count), transient)
        }
        guard status == SQLITE_OK, sqlite3_bind_text(query, 1, key, -1, transient) == SQLITE_OK else { throw storageError }
        _ = try step(query)
    }
}

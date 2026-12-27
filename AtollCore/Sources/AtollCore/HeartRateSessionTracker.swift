import Foundation

/// A single timestamped heart rate sample stored for sparkline charts.
public struct HeartRateSample: Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let bpm: Int
    public let timestamp: Date

    public init(id: UUID = UUID(), bpm: Int, timestamp: Date) {
        self.id = id
        self.bpm = bpm
        self.timestamp = timestamp
    }
}

/// Snapshot of the active heart rate monitoring session.
public struct HeartRateSessionSnapshot: Equatable, Sendable {
    public let currentBPM: Int
    public let minBPM: Int
    public let maxBPM: Int
    public let averageBPM: Int
    public let sampleCount: Int
    public let sessionStartDate: Date
    public let lastSampleDate: Date?
    public let sensorContact: SensorContactStatus
    public let history: [HeartRateSample]

    public static let empty = HeartRateSessionSnapshot(
        currentBPM: 0,
        minBPM: 0,
        maxBPM: 0,
        averageBPM: 0,
        sampleCount: 0,
        sessionStartDate: Date(),
        lastSampleDate: nil,
        sensorContact: .notSupported,
        history: []
    )
}

/// Pure-Swift tracker that maintains min/max/average BPM, a bounded history ring buffer,
/// and stale-signal detection for an active Fitbit Air HR session.
public struct HeartRateSessionTracker: Sendable {
    public let maxHistoryCount: Int
    public let staleThresholdSeconds: TimeInterval

    private var sessionStartDate: Date
    private var currentBPM: Int = 0
    private var minBPM: Int = 0
    private var maxBPM: Int = 0
    private var sumBPM: Int = 0
    private var sampleCount: Int = 0
    private var lastSampleDate: Date?
    private var sensorContact: SensorContactStatus = .notSupported
    private var history: [HeartRateSample] = []

    public init(
        maxHistoryCount: Int = 90,
        staleThresholdSeconds: TimeInterval = 10.0,
        startDate: Date = Date()
    ) {
        self.maxHistoryCount = max(1, maxHistoryCount)
        self.staleThresholdSeconds = max(1.0, staleThresholdSeconds)
        self.sessionStartDate = startDate
    }

    public var snapshot: HeartRateSessionSnapshot {
        let average = sampleCount > 0 ? Int((Double(sumBPM) / Double(sampleCount)).rounded()) : 0
        return HeartRateSessionSnapshot(
            currentBPM: currentBPM,
            minBPM: minBPM,
            maxBPM: maxBPM,
            averageBPM: average,
            sampleCount: sampleCount,
            sessionStartDate: sessionStartDate,
            lastSampleDate: lastSampleDate,
            sensorContact: sensorContact,
            history: history
        )
    }

    /// Records a newly decoded BLE Heart Rate measurement.
    /// Zero-BPM readings (common when the Fitbit Air is off-wrist) update contact status
    /// without corrupting session min/max/average stats.
    public mutating func record(_ measurement: HeartRateMeasurement) {
        sensorContact = measurement.sensorContact
        lastSampleDate = measurement.timestamp

        guard measurement.bpm > 0 else {
            currentBPM = 0
            return
        }

        currentBPM = measurement.bpm
        if sampleCount == 0 {
            minBPM = measurement.bpm
            maxBPM = measurement.bpm
        } else {
            minBPM = min(minBPM, measurement.bpm)
            maxBPM = max(maxBPM, measurement.bpm)
        }

        sumBPM += measurement.bpm
        sampleCount += 1

        history.append(HeartRateSample(bpm: measurement.bpm, timestamp: measurement.timestamp))
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }
    }

    /// Returns true if we have received at least one sample and no new sample arrived within `staleThresholdSeconds`.
    public func isSignalStale(at now: Date = Date()) -> Bool {
        guard let lastSampleDate else { return false }
        return now.timeIntervalSince(lastSampleDate) >= staleThresholdSeconds
    }

    /// Resets all session statistics and sets a fresh start timestamp.
    public mutating func reset(startDate: Date = Date()) {
        sessionStartDate = startDate
        currentBPM = 0
        minBPM = 0
        maxBPM = 0
        sumBPM = 0
        sampleCount = 0
        lastSampleDate = nil
        sensorContact = .notSupported
        history.removeAll(keepingCapacity: true)
    }
}

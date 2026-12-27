import ActivityKit
import Foundation

/// ActivityKit attributes shared between the main Atoll app and the Dynamic Island Widget Extension.
public struct HeartRateActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var bpm: Int
        public var minBPM: Int
        public var maxBPM: Int
        public var averageBPM: Int
        public var zone: HeartRateZone
        public var connectionState: LiveConnectionState
        public var batteryLevel: Int?
        public var sensorContactDetected: Bool
        public var lastUpdated: Date

        public init(
            bpm: Int,
            minBPM: Int,
            maxBPM: Int,
            averageBPM: Int,
            zone: HeartRateZone,
            connectionState: LiveConnectionState,
            batteryLevel: Int? = nil,
            sensorContactDetected: Bool = true,
            lastUpdated: Date = Date()
        ) {
            self.bpm = bpm
            self.minBPM = minBPM
            self.maxBPM = maxBPM
            self.averageBPM = averageBPM
            self.zone = zone
            self.connectionState = connectionState
            self.batteryLevel = batteryLevel
            self.sensorContactDetected = sensorContactDetected
            self.lastUpdated = lastUpdated
        }

        public var formattedBPM: String {
            bpm > 0 ? "\(bpm)" : "--"
        }

        public var isLive: Bool {
            connectionState == .connected && bpm > 0 && sensorContactDetected
        }
    }

    /// Display name of the connected heart rate sensor (e.g. "Fitbit Air").
    public let deviceName: String

    /// Session start timestamp used by SwiftUI's native live timer in Dynamic Island / Lock Screen.
    public let sessionStartDate: Date

    /// User-configured maximum heart rate for intensity gauge calculations.
    public let maxHeartRate: Int

    public init(
        deviceName: String,
        sessionStartDate: Date = Date(),
        maxHeartRate: Int = 190
    ) {
        self.deviceName = deviceName
        self.sessionStartDate = sessionStartDate
        self.maxHeartRate = maxHeartRate
    }
}

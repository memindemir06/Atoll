import Foundation

/// Connection state shared between the BLE manager and Live Activity / Dynamic Island UI.
public enum LiveConnectionState: String, Codable, Hashable, Sendable {
    case connected
    case reconnecting
    case signalStale
    case disconnected
}

/// Gatekeeper that prevents excessive ActivityKit updates while guaranteeing immediate
/// delivery of important transitions (connection changes, HR zone shifts, workout state changes, or first reading).
public struct LiveActivityThrottler: Sendable {
    public let minimumInterval: TimeInterval

    private var lastPushDate: Date?
    private var lastBPM: Int?
    private var lastZone: HeartRateZone?
    private var lastConnectionState: LiveConnectionState?
    private var lastStateSignature: String?

    public init(minimumInterval: TimeInterval = 1.0) {
        self.minimumInterval = max(0.0, minimumInterval)
    }

    /// Evaluates whether a new Live Activity update should be pushed right now.
    /// If it returns `true`, internal state is updated to record this push.
    public mutating func shouldPushUpdate(
        bpm: Int,
        zone: HeartRateZone,
        connectionState: LiveConnectionState,
        stateSignature: String = "",
        now: Date = Date()
    ) -> Bool {
        // Always push the very first update.
        guard let lastPushDate else {
            recordPush(bpm: bpm, zone: zone, connectionState: connectionState, stateSignature: stateSignature, now: now)
            return true
        }

        // Always push immediately on connection state, HR zone, or workout phase/set changes.
        if connectionState != lastConnectionState || zone != lastZone || stateSignature != lastStateSignature {
            recordPush(bpm: bpm, zone: zone, connectionState: connectionState, stateSignature: stateSignature, now: now)
            return true
        }

        // Skip redundant identical payloads.
        if bpm == lastBPM {
            return false
        }

        // Enforce minimum interval between routine BPM updates.
        if now.timeIntervalSince(lastPushDate) >= minimumInterval {
            recordPush(bpm: bpm, zone: zone, connectionState: connectionState, stateSignature: stateSignature, now: now)
            return true
        }

        return false
    }

    public mutating func reset() {
        lastPushDate = nil
        lastBPM = nil
        lastZone = nil
        lastConnectionState = nil
        lastStateSignature = nil
    }

    private mutating func recordPush(
        bpm: Int,
        zone: HeartRateZone,
        connectionState: LiveConnectionState,
        stateSignature: String,
        now: Date
    ) {
        lastPushDate = now
        lastBPM = bpm
        lastZone = zone
        lastConnectionState = connectionState
        lastStateSignature = stateSignature
    }
}

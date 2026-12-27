import Foundation
import Testing
@testable import AtollCore

@Suite("AtollCore BLE & Session Tests")
struct AtollCoreTests {

    // MARK: - BLE 0x2A37 Heart Rate Packet Parsing

    @Test("Parses 8-bit BPM with no optional fields")
    func parseUInt8HeartRateNoOptionalFields() throws {
        let data = Data([0x00, 0x4A]) // 74 BPM
        let m = try HeartRateMeasurement.parse(from: data)

        #expect(m.bpm == 74)
        #expect(m.sensorContact == .notSupported)
        #expect(m.energyExpendedKJ == nil)
        #expect(m.rrIntervalsMS.isEmpty)
    }

    @Test("Parses 8-bit BPM with sensor contact detected")
    func parseUInt8HeartRateWithContactDetected() throws {
        let data = Data([0x06, 138])
        let m = try HeartRateMeasurement.parse(from: data)

        #expect(m.bpm == 138)
        #expect(m.sensorContact == .detected)
        #expect(m.sensorContact.isUsable)
    }

    @Test("Parses 8-bit BPM with sensor contact not detected")
    func parseUInt8HeartRateWithContactNotDetected() throws {
        let data = Data([0x04, 0])
        let m = try HeartRateMeasurement.parse(from: data)

        #expect(m.bpm == 0)
        #expect(m.sensorContact == .notDetected)
        #expect(!m.sensorContact.isUsable)
    }

    @Test("Parses 16-bit BPM with energy expended and multiple RR intervals")
    func parseUInt16HeartRateWithEnergyAndRRIntervals() throws {
        // Flags = 0x1F (UInt16 HR, contact detected, energy, RR intervals)
        // HR = 260 (0x0104 LE), Energy = 512 kJ (0x0200 LE), RR1 = 1024 (1000ms), RR2 = 512 (500ms)
        let data = Data([0x1F, 0x04, 0x01, 0x00, 0x02, 0x00, 0x04, 0x00, 0x02])
        let m = try HeartRateMeasurement.parse(from: data)

        #expect(m.bpm == 260)
        #expect(m.sensorContact == .detected)
        #expect(m.energyExpendedKJ == 512)
        #expect(m.rrIntervalsMS.count == 2)
        #expect(abs(m.rrIntervalsMS[0] - 1000.0) < 0.001)
        #expect(abs(m.rrIntervalsMS[1] - 500.0) < 0.001)
    }

    @Test("Rejects empty and truncated BLE packets safely")
    func parseMalformedPacketsThrowExpectedErrors() {
        #expect(throws: HeartRatePacketError.emptyPayload) {
            try HeartRateMeasurement.parse(from: Data())
        }
        #expect(throws: HeartRatePacketError.truncatedHeartRate) {
            try HeartRateMeasurement.parse(from: Data([0x00]))
        }
        #expect(throws: HeartRatePacketError.truncatedHeartRate) {
            try HeartRateMeasurement.parse(from: Data([0x01, 0x50]))
        }
        #expect(throws: HeartRatePacketError.truncatedEnergyExpended) {
            try HeartRateMeasurement.parse(from: Data([0x08, 0x50, 0x01]))
        }
        #expect(throws: HeartRatePacketError.truncatedRRInterval) {
            try HeartRateMeasurement.parse(from: Data([0x10, 0x50, 0x00, 0x04, 0x01]))
        }
    }

    // MARK: - Heart Rate Zones

    @Test("Classifies heart rate zones accurately across boundaries")
    func heartRateZoneClassification() {
        let maxHR = 200
        #expect(HeartRateZone.classify(bpm: 0, maxHeartRate: maxHR) == .resting)
        #expect(HeartRateZone.classify(bpm: 95, maxHeartRate: maxHR) == .resting)
        #expect(HeartRateZone.classify(bpm: 100, maxHeartRate: maxHR) == .warmUp)
        #expect(HeartRateZone.classify(bpm: 120, maxHeartRate: maxHR) == .fatBurn)
        #expect(HeartRateZone.classify(bpm: 145, maxHeartRate: maxHR) == .cardio)
        #expect(HeartRateZone.classify(bpm: 165, maxHeartRate: maxHR) == .peak)
        #expect(HeartRateZone.classify(bpm: 185, maxHeartRate: maxHR) == .maximum)
    }

    // MARK: - Session Tracker

    @Test("Tracks min/max/avg, bounded ring buffer, off-wrist 0 BPM, and stale signal")
    func sessionTrackerStatsAndRingBuffer() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = HeartRateSessionTracker(maxHistoryCount: 3, staleThresholdSeconds: 10, startDate: start)

        tracker.record(HeartRateMeasurement(bpm: 100, sensorContact: .detected, timestamp: start.addingTimeInterval(1)))
        tracker.record(HeartRateMeasurement(bpm: 120, sensorContact: .detected, timestamp: start.addingTimeInterval(2)))
        tracker.record(HeartRateMeasurement(bpm: 140, sensorContact: .detected, timestamp: start.addingTimeInterval(3)))
        tracker.record(HeartRateMeasurement(bpm: 160, sensorContact: .detected, timestamp: start.addingTimeInterval(4)))

        // Off-wrist 0 BPM should not drag minBPM down to 0 or skew average
        tracker.record(HeartRateMeasurement(bpm: 0, sensorContact: .notDetected, timestamp: start.addingTimeInterval(5)))

        let snap = tracker.snapshot
        #expect(snap.currentBPM == 0)
        #expect(snap.minBPM == 100)
        #expect(snap.maxBPM == 160)
        #expect(snap.averageBPM == 130)
        #expect(snap.sampleCount == 4)
        #expect(snap.sensorContact == .notDetected)
        #expect(snap.history.map(\.bpm) == [120, 140, 160])

        #expect(!tracker.isSignalStale(at: start.addingTimeInterval(14)))
        #expect(tracker.isSignalStale(at: start.addingTimeInterval(15)))
    }

    // MARK: - Live Activity Throttler

    @Test("Throttles routine updates while bypassing immediately for zone/connection changes")
    func liveActivityThrottler() {
        var throttler = LiveActivityThrottler(minimumInterval: 1.0)
        let t0 = Date(timeIntervalSince1970: 2_000)

        let p1 = throttler.shouldPushUpdate(bpm: 120, zone: .fatBurn, connectionState: .connected, now: t0)
        let p2 = throttler.shouldPushUpdate(bpm: 120, zone: .fatBurn, connectionState: .connected, now: t0.addingTimeInterval(2.0))
        let p3 = throttler.shouldPushUpdate(bpm: 122, zone: .fatBurn, connectionState: .connected, now: t0.addingTimeInterval(0.4))
        let p4 = throttler.shouldPushUpdate(bpm: 123, zone: .fatBurn, connectionState: .connected, now: t0.addingTimeInterval(1.1))
        let p5 = throttler.shouldPushUpdate(bpm: 142, zone: .cardio, connectionState: .connected, now: t0.addingTimeInterval(1.2))
        let p6 = throttler.shouldPushUpdate(bpm: 142, zone: .cardio, connectionState: .reconnecting, now: t0.addingTimeInterval(1.25))

        #expect(p1)
        #expect(!p2)
        #expect(!p3)
        #expect(p4)
        #expect(p5)
        #expect(p6)
    }

    // MARK: - Fitbit Device Matching

    @Test("Identifies Fitbit devices by peripheral name")
    func fitbitNameHeuristic() {
        #expect(FitbitBLEConstants.isLikelyFitbitDevice(name: "Fitbit Air"))
        #expect(FitbitBLEConstants.isLikelyFitbitDevice(name: "fitbit charge 6"))
        #expect(!FitbitBLEConstants.isLikelyFitbitDevice(name: "Polar H10"))
        #expect(!FitbitBLEConstants.isLikelyFitbitDevice(name: nil))
    }
}

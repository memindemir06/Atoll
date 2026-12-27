import Foundation
import Observation
import SwiftUI
import UIKit

/// Central coordinator binding the CoreBluetooth Fitbit Air stream, session statistics,
/// watchdog staleness monitoring, Simulator Demo Mode, and the Dynamic Island Live Activity.
@MainActor
@Observable
public final class HeartRateMonitorViewModel {
    // MARK: - Observable UI State

    public private(set) var bluetoothStatus: BluetoothStatus = .unknown
    public private(set) var connectionState: LiveConnectionState = .disconnected
    public private(set) var connectedDeviceName: String = "Fitbit Air"
    public private(set) var discoveredDevices: [DiscoveredHeartRateDevice] = []
    public private(set) var isScanning: Bool = false
    public private(set) var batteryLevel: Int?
    public private(set) var snapshot: HeartRateSessionSnapshot = .empty
    public private(set) var isDynamicIslandActive: Bool = false
    public private(set) var isDemoModeActive: Bool = false
    public var alertMessage: String?

    // MARK: - User Preferences

    public var maxHeartRate: Int {
        didSet {
            let clamped = max(120, min(220, maxHeartRate))
            if clamped != maxHeartRate {
                maxHeartRate = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.maxHRKey)
        }
    }

    public var autoStartDynamicIsland: Bool {
        didSet {
            UserDefaults.standard.set(autoStartDynamicIsland, forKey: Self.autoStartIslandKey)
        }
    }

    public var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: Self.keepAwakeKey)
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && (connectionState == .connected || isDemoModeActive)
        }
    }

    // MARK: - Computed Properties

    public var currentZone: HeartRateZone {
        HeartRateZone.classify(bpm: snapshot.currentBPM, maxHeartRate: maxHeartRate)
    }

    public var intensityFraction: Double {
        HeartRateZone.intensityFraction(bpm: snapshot.currentBPM, maxHeartRate: maxHeartRate)
    }

    public var hasSavedDevice: Bool {
        UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey) != nil
    }

    public var savedDeviceName: String? {
        UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralNameKey)
    }

    // MARK: - Dependencies & Timers

    private let bleManager = FitbitHeartRateManager()
    private let liveActivityManager = HeartRateLiveActivityManager()
    private var sessionTracker = HeartRateSessionTracker(maxHistoryCount: 90, staleThresholdSeconds: 10.0)
    private var watchdogTask: Task<Void, Never>?
    private var demoTask: Task<Void, Never>?

    private static let maxHRKey = "atoll.settings.maxHeartRate"
    private static let autoStartIslandKey = "atoll.settings.autoStartDynamicIsland"
    private static let keepAwakeKey = "atoll.settings.keepScreenAwake"

    // MARK: - Initialization

    public init() {
        let savedMaxHR = UserDefaults.standard.integer(forKey: Self.maxHRKey)
        self.maxHeartRate = savedMaxHR > 0 ? savedMaxHR : 190

        if UserDefaults.standard.object(forKey: Self.autoStartIslandKey) == nil {
            self.autoStartDynamicIsland = true
        } else {
            self.autoStartDynamicIsland = UserDefaults.standard.bool(forKey: Self.autoStartIslandKey)
        }

        self.keepScreenAwake = UserDefaults.standard.bool(forKey: Self.keepAwakeKey)
        self.isDynamicIslandActive = liveActivityManager.isActivityActive

        if let savedName = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralNameKey), !savedName.isEmpty {
            self.connectedDeviceName = savedName
        }

        wireBLECallbacks()
        startWatchdog()
    }

    // MARK: - Public Actions

    public func startScanning() {
        guard !isDemoModeActive else { return }
        isScanning = true
        bleManager.startScanning()
    }

    public func stopScanning() {
        isScanning = false
        bleManager.stopScanning()
    }

    public func connect(to device: DiscoveredHeartRateDevice) {
        stopDemoMode()
        isScanning = false
        connectedDeviceName = device.name
        sessionTracker.reset()
        snapshot = sessionTracker.snapshot
        batteryLevel = nil
        bleManager.connect(deviceID: device.id)
    }

    public func reconnectSavedDevice() {
        stopDemoMode()
        bleManager.reconnectLastDevice()
    }

    public func disconnect() {
        stopDemoMode()
        bleManager.disconnect()
        connectionState = .disconnected
        batteryLevel = nil
        UIApplication.shared.isIdleTimerDisabled = false

        Task {
            await stopDynamicIsland()
        }
    }

    public func forgetSavedDevice() {
        disconnect()
        bleManager.forgetSavedDevice()
        connectedDeviceName = "Fitbit Air"
    }

    public func resetSessionStats() {
        sessionTracker.reset()
        snapshot = sessionTracker.snapshot
        if isDynamicIslandActive {
            liveActivityManager.update(state: makeActivityState(), force: true)
        }
    }

    public func toggleDynamicIsland() {
        Task {
            if isDynamicIslandActive {
                await stopDynamicIsland()
            } else {
                await startDynamicIsland()
            }
        }
    }

    public func startDynamicIsland() async {
        do {
            try await liveActivityManager.start(
                deviceName: connectedDeviceName,
                sessionStartDate: snapshot.sessionStartDate,
                maxHeartRate: maxHeartRate,
                initialState: makeActivityState()
            )
            isDynamicIslandActive = liveActivityManager.isActivityActive
        } catch {
            alertMessage = error.localizedDescription
            isDynamicIslandActive = liveActivityManager.isActivityActive
        }
    }

    public func stopDynamicIsland() async {
        let finalState = makeActivityState(overrideConnection: .disconnected)
        await liveActivityManager.endAll(finalState: finalState, dismissalPolicy: .immediate)
        isDynamicIslandActive = false
    }

    /// Simulates a realistic Fitbit Air heart rate stream so you can preview the Dynamic Island
    /// on iPhone 15 Simulator or without wearing the band.
    public func toggleDemoMode() {
        if isDemoModeActive {
            stopDemoMode()
        } else {
            startDemoMode()
        }
    }

    public func handleDeepLink(_ url: URL) {
        guard url.scheme == "atoll" else { return }
        switch url.host {
        case "disconnect":
            disconnect()
        default:
            break
        }
    }

    // MARK: - Private Helpers

    private func wireBLECallbacks() {
        bleManager.onBluetoothStatusChange = { [weak self] status in
            guard let self else { return }
            self.bluetoothStatus = status
            if status == .poweredOn, self.hasSavedDevice, self.connectionState == .disconnected, !self.isDemoModeActive {
                self.bleManager.reconnectLastDevice()
            }
        }

        bleManager.onDiscoveredDevicesChange = { [weak self] devices in
            self?.discoveredDevices = devices
        }

        bleManager.onConnectionStateChange = { [weak self] state, deviceName in
            guard let self else { return }
            if let deviceName, !deviceName.isEmpty {
                self.connectedDeviceName = deviceName
            }
            self.connectionState = state
            UIApplication.shared.isIdleTimerDisabled = self.keepScreenAwake && state == .connected

            if state == .connected {
                if self.autoStartDynamicIsland && !self.isDynamicIslandActive {
                    Task {
                        await self.startDynamicIsland()
                    }
                } else if self.isDynamicIslandActive {
                    self.liveActivityManager.update(state: self.makeActivityState(), force: true)
                }
            } else if self.isDynamicIslandActive {
                self.liveActivityManager.update(state: self.makeActivityState(), force: true)
            }
        }

        bleManager.onMeasurement = { [weak self] measurement in
            guard let self else { return }
            self.handleIncomingMeasurement(measurement)
        }

        bleManager.onBatteryLevel = { [weak self] level in
            guard let self else { return }
            self.batteryLevel = level
            if self.isDynamicIslandActive {
                self.liveActivityManager.update(state: self.makeActivityState(), force: false)
            }
        }

        bleManager.onError = { [weak self] message in
            self?.alertMessage = message
        }
    }

    private func handleIncomingMeasurement(_ measurement: HeartRateMeasurement) {
        if connectionState == .signalStale || connectionState == .reconnecting {
            connectionState = .connected
        }

        sessionTracker.record(measurement)
        snapshot = sessionTracker.snapshot

        if isDynamicIslandActive {
            liveActivityManager.update(state: makeActivityState(), force: false)
        } else if autoStartDynamicIsland && measurement.bpm > 0 {
            Task {
                await startDynamicIsland()
            }
        }
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                if self.connectionState == .connected,
                   !self.isDemoModeActive,
                   self.sessionTracker.isSignalStale() {
                    self.connectionState = .signalStale
                    if self.isDynamicIslandActive {
                        self.liveActivityManager.update(state: self.makeActivityState(), force: true)
                    }
                }
            }
        }
    }

    private func startDemoMode() {
        bleManager.disconnect()
        isScanning = false
        isDemoModeActive = true
        connectedDeviceName = "Fitbit Air (Demo)"
        batteryLevel = 84
        connectionState = .connected
        sessionTracker.reset()
        snapshot = sessionTracker.snapshot

        if autoStartDynamicIsland && !isDynamicIslandActive {
            Task {
                await startDynamicIsland()
            }
        }

        demoTask?.cancel()
        demoTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Smooth realistic workout curve oscillating between 92 and 168 BPM
                let wave = sin(Double(tick) * 0.14)
                let jitter = Int.random(in: -2...2)
                let simulatedBPM = max(62, min(185, 130 + Int(wave * 36.0) + jitter))
                let sample = HeartRateMeasurement(
                    bpm: simulatedBPM,
                    sensorContact: .detected,
                    timestamp: Date()
                )
                self.handleIncomingMeasurement(sample)
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func stopDemoMode() {
        demoTask?.cancel()
        demoTask = nil
        if isDemoModeActive {
            isDemoModeActive = false
            connectionState = .disconnected
            batteryLevel = nil
            if isDynamicIslandActive {
                Task { await stopDynamicIsland() }
            }
        }
    }

    private func makeActivityState(
        overrideConnection: LiveConnectionState? = nil
    ) -> HeartRateActivityAttributes.ContentState {
        HeartRateActivityAttributes.ContentState(
            bpm: snapshot.currentBPM,
            minBPM: snapshot.minBPM,
            maxBPM: snapshot.maxBPM,
            averageBPM: snapshot.averageBPM,
            zone: currentZone,
            connectionState: overrideConnection ?? connectionState,
            batteryLevel: batteryLevel,
            sensorContactDetected: snapshot.sensorContact.isUsable,
            lastUpdated: Date()
        )
    }
}

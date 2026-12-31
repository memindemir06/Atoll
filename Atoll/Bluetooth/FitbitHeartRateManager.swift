@preconcurrency import CoreBluetooth
import Foundation

/// A discovered Bluetooth Low Energy heart rate monitor.
public struct DiscoveredHeartRateDevice: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let isLikelyFitbit: Bool
    public let isAlreadyConnectedToSystem: Bool

    public init(
        id: UUID,
        name: String,
        rssi: Int,
        isLikelyFitbit: Bool,
        isAlreadyConnectedToSystem: Bool
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.isLikelyFitbit = isLikelyFitbit
        self.isAlreadyConnectedToSystem = isAlreadyConnectedToSystem
    }
}

/// High-level Bluetooth radio & permission state.
public enum BluetoothStatus: Equatable, Sendable {
    case unknown
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported

    public var message: String {
        switch self {
        case .unknown:
            return "Initializing Bluetooth..."
        case .poweredOn:
            return "Bluetooth Ready"
        case .poweredOff:
            return "Bluetooth is turned off. Turn it on in iOS Settings or Control Center."
        case .unauthorized:
            return "Bluetooth access is denied. Enable Bluetooth for Atoll in iOS Settings."
        case .unsupported:
            return "Bluetooth Low Energy is not supported on this device."
        }
    }
}

/// CoreBluetooth Central Manager dedicated to receiving live Heart Rate Measurement (0x2A37)
/// notifications from Fitbit Air (or any standard BLE Heart Rate Profile sensor), including in the background.
public final class FitbitHeartRateManager: NSObject, @unchecked Sendable {
    private let heartRateServiceUUID = CBUUID(string: FitbitBLEConstants.heartRateServiceUUID)
    private let heartRateMeasurementUUID = CBUUID(string: FitbitBLEConstants.heartRateMeasurementCharacteristicUUID)
    private let batteryServiceUUID = CBUUID(string: FitbitBLEConstants.batteryServiceUUID)
    private let batteryLevelUUID = CBUUID(string: FitbitBLEConstants.batteryLevelCharacteristicUUID)

    private let queue = DispatchQueue(label: "com.atoll.ble.central", qos: .userInitiated)
    private var centralManager: CBCentralManager?
    private var scanRequested = false

    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var discoveredMeta: [UUID: DiscoveredHeartRateDevice] = [:]
    private var activePeripheral: CBPeripheral?
    private var shouldAutoReconnect = false
    private var isScanning = false
    private var isSessionActive = false

    // Main-actor callbacks consumed by HeartRateMonitorViewModel
    public var onBluetoothStatusChange: (@MainActor @Sendable (BluetoothStatus) -> Void)?
    public var onDiscoveredDevicesChange: (@MainActor @Sendable ([DiscoveredHeartRateDevice]) -> Void)?
    public var onConnectionStateChange: (@MainActor @Sendable (LiveConnectionState, String?) -> Void)?
    public var onMeasurement: (@MainActor @Sendable (HeartRateMeasurement) -> Void)?
    public var onBatteryLevel: (@MainActor @Sendable (Int) -> Void)?
    public var onError: (@MainActor @Sendable (String) -> Void)?

    public override init() {
        super.init()
        if UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey) != nil {
            _ = radio()
        }
    }

    // Do not request Bluetooth permission just to log a workout without a sensor.
    private func radio() -> CBCentralManager {
        if let centralManager { return centralManager }
        let manager = CBCentralManager(
            delegate: self,
            queue: queue,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: FitbitBLEConstants.centralRestorationIdentifier,
                CBCentralManagerOptionShowPowerAlertKey: false
            ]
        )
        centralManager = manager
        return manager
    }

    // MARK: - Public Controls

    /// Starts scanning for standard BLE Heart Rate Service (0x180D) devices and immediately
    /// queries iOS for peripherals already connected to the system (critical for Fitbit Air).
    public func startScanning() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.radio().state == .poweredOn else {
                self.scanRequested = true
                self.emitStatus(self.mapState(self.radio().state))
                return
            }

            self.scanRequested = false
            self.discoveredMeta.removeAll()
            self.discoveredPeripherals.removeAll()

            // 1. Check peripherals already connected to iOS (e.g., Fitbit Air via Google Health)
            let alreadyConnected = self.radio().retrieveConnectedPeripherals(withServices: [self.heartRateServiceUUID])
            for peripheral in alreadyConnected {
                self.registerDiscovered(peripheral: peripheral, rssi: -45, alreadyConnected: true)
            }

            // 2. Scan for advertising 0x180D Heart Rate sensors (explicit service UUID required for background)
            self.isScanning = true
            self.radio().scanForPeripherals(
                withServices: [self.heartRateServiceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
            self.emitDiscoveredDevices()
        }
    }

    public func stopScanning() {
        queue.async { [weak self] in
            guard let self else { return }
            self.scanRequested = false
            if self.isScanning {
                self.radio().stopScan()
                self.isScanning = false
            }
        }
    }

    /// Connects to a discovered peripheral by its CoreBluetooth UUID and saves it for future auto-reconnect.
    public func connect(deviceID: UUID) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.radio().state == .poweredOn else {
                self.emitError("Bluetooth must be powered on to connect.")
                return
            }

            self.scanRequested = false
            if self.isScanning {
                self.radio().stopScan()
                self.isScanning = false
            }

            let peripheral: CBPeripheral?
            if let cached = self.discoveredPeripherals[deviceID] {
                peripheral = cached
            } else {
                peripheral = self.radio().retrievePeripherals(withIdentifiers: [deviceID]).first
            }

            guard let target = peripheral else {
                self.emitError("Could not find the selected device. Make sure Share Heart Rate is enabled in Google Health.")
                return
            }

            self.isSessionActive = true
            self.connectInternal(target)
        }
    }

    /// Attempts to connect to the last saved Fitbit peripheral for an active workout session.
    /// Does nothing when no saved device exists; never runs while idle.
    public func connectForSession() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isSessionActive = true
            guard let uuidString = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey),
                  let uuid = UUID(uuidString: uuidString) else {
                return
            }

            guard self.radio().state == .poweredOn else { return }
            if let peripheral = self.radio().retrievePeripherals(withIdentifiers: [uuid]).first {
                self.connectInternal(peripheral)
            }
        }
    }

    /// Disconnects cleanly and disables automatic background reconnection (returns to idle).
    public func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isSessionActive = false
            self.shouldAutoReconnect = false
            self.scanRequested = false
            if self.isScanning {
                self.radio().stopScan()
                self.isScanning = false
            }
            if let peripheral = self.activePeripheral {
                self.radio().cancelPeripheralConnection(peripheral)
                self.activePeripheral = nil
            }
            self.emitConnectionState(.disconnected, deviceName: nil)
        }
    }

    /// Clears the saved peripheral identifier so the app won't auto-reconnect to it.
    public func forgetSavedDevice() {
        UserDefaults.standard.removeObject(forKey: FitbitBLEConstants.lastPeripheralUUIDKey)
        UserDefaults.standard.removeObject(forKey: FitbitBLEConstants.lastPeripheralNameKey)
    }

    // MARK: - Internal Helpers

    private func connectInternal(_ peripheral: CBPeripheral) {
        if let existing = activePeripheral, existing.identifier != peripheral.identifier {
            radio().cancelPeripheralConnection(existing)
        }

        activePeripheral = peripheral
        peripheral.delegate = self
        shouldAutoReconnect = true

        let displayName = resolvedName(for: peripheral)
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: FitbitBLEConstants.lastPeripheralUUIDKey)
        UserDefaults.standard.set(displayName, forKey: FitbitBLEConstants.lastPeripheralNameKey)

        emitConnectionState(.reconnecting, deviceName: displayName)
        radio().connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
        ])
    }

    private func registerDiscovered(peripheral: CBPeripheral, rssi: Int, alreadyConnected: Bool) {
        discoveredPeripherals[peripheral.identifier] = peripheral
        let name = resolvedName(for: peripheral)
        let device = DiscoveredHeartRateDevice(
            id: peripheral.identifier,
            name: name,
            rssi: rssi,
            isLikelyFitbit: FitbitBLEConstants.isLikelyFitbitDevice(name: name),
            isAlreadyConnectedToSystem: alreadyConnected
        )
        discoveredMeta[peripheral.identifier] = device
    }

    private func resolvedName(for peripheral: CBPeripheral) -> String {
        if let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let savedID = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey),
           savedID == peripheral.identifier.uuidString,
           let savedName = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralNameKey),
           !savedName.isEmpty {
            return savedName
        }
        return "Fitbit HR Sensor"
    }

    private func mapState(_ state: CBManagerState) -> BluetoothStatus {
        switch state {
        case .poweredOn: return .poweredOn
        case .poweredOff: return .poweredOff
        case .unauthorized: return .unauthorized
        case .unsupported: return .unsupported
        case .resetting, .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    private func emitStatus(_ status: BluetoothStatus) {
        let handler = onBluetoothStatusChange
        Task { @MainActor in handler?(status) }
    }

    private func emitDiscoveredDevices() {
        let sorted = discoveredMeta.values.sorted { lhs, rhs in
            if lhs.isLikelyFitbit != rhs.isLikelyFitbit {
                return lhs.isLikelyFitbit && !rhs.isLikelyFitbit
            }
            if lhs.isAlreadyConnectedToSystem != rhs.isAlreadyConnectedToSystem {
                return lhs.isAlreadyConnectedToSystem && !rhs.isAlreadyConnectedToSystem
            }
            return lhs.rssi > rhs.rssi
        }
        let handler = onDiscoveredDevicesChange
        Task { @MainActor in handler?(sorted) }
    }

    private func emitConnectionState(_ state: LiveConnectionState, deviceName: String?) {
        let handler = onConnectionStateChange
        Task { @MainActor in handler?(state, deviceName) }
    }

    private func emitMeasurement(_ measurement: HeartRateMeasurement) {
        let handler = onMeasurement
        Task { @MainActor in handler?(measurement) }
    }

    private func emitBattery(_ level: Int) {
        let handler = onBatteryLevel
        Task { @MainActor in handler?(level) }
    }

    private func emitError(_ message: String) {
        let handler = onError
        Task { @MainActor in handler?(message) }
    }
}

// MARK: - CBCentralManagerDelegate

extension FitbitHeartRateManager: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let status = mapState(central.state)
        emitStatus(status)

        if central.state == .poweredOn {
            if scanRequested { startScanning() }
            if isSessionActive, let peripheral = activePeripheral, shouldAutoReconnect {
                if peripheral.state == .connected {
                    peripheral.delegate = self
                    peripheral.discoverServices([heartRateServiceUUID, batteryServiceUUID])
                } else {
                    central.connect(peripheral, options: [
                        CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
                    ])
                }
            } else if isSessionActive, activePeripheral == nil {
                if let uuidString = UserDefaults.standard.string(forKey: FitbitBLEConstants.lastPeripheralUUIDKey),
                   let uuid = UUID(uuidString: uuidString),
                   let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first {
                    connectInternal(peripheral)
                }
            }
        } else if central.state == .poweredOff {
            emitConnectionState(.disconnected, deviceName: activePeripheral.map(resolvedName(for:)))
        }
    }

    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let restored = peripherals.first else {
            return
        }

        // Only keep restored BLE connections alive if an active workout session exists on disk.
        let hasActiveSession = WorkoutPersistenceStore.shared.loadActiveSession() != nil
        guard hasActiveSession else {
            shouldAutoReconnect = false
            isSessionActive = false
            central.cancelPeripheralConnection(restored)
            return
        }

        isSessionActive = true
        activePeripheral = restored
        restored.delegate = self
        shouldAutoReconnect = true

        let name = resolvedName(for: restored)
        if restored.state == .connected {
            emitConnectionState(.connected, deviceName: name)
            restored.discoverServices([heartRateServiceUUID, batteryServiceUUID])
        } else {
            emitConnectionState(.reconnecting, deviceName: name)
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiValue = RSSI.intValue == 127 ? -100 : RSSI.intValue
        registerDiscovered(peripheral: peripheral, rssi: rssiValue, alreadyConnected: false)
        emitDiscoveredDevices()
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isSessionActive, activePeripheral?.identifier == peripheral.identifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        activePeripheral = peripheral
        peripheral.delegate = self
        let name = resolvedName(for: peripheral)
        emitConnectionState(.connected, deviceName: name)
        peripheral.discoverServices([heartRateServiceUUID, batteryServiceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard isSessionActive, activePeripheral?.identifier == peripheral.identifier else { return }
        let reason = error?.localizedDescription ?? "Connection failed."
        emitError("Could not connect to \(resolvedName(for: peripheral)): \(reason)")
        if shouldAutoReconnect {
            emitConnectionState(.reconnecting, deviceName: resolvedName(for: peripheral))
            central.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
            ])
        } else {
            emitConnectionState(.disconnected, deviceName: nil)
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard isSessionActive, activePeripheral?.identifier == peripheral.identifier else { return }
        let name = resolvedName(for: peripheral)
        if shouldAutoReconnect, central.state == .poweredOn {
            // CoreBluetooth keeps a pending connection request alive in the background
            // and automatically reconnects as soon as the Fitbit Air resumes broadcasting.
            emitConnectionState(.reconnecting, deviceName: name)
            central.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
            ])
        } else {
            activePeripheral = nil
            emitConnectionState(.disconnected, deviceName: nil)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension FitbitHeartRateManager: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            emitError("Service discovery failed: \(error.localizedDescription)")
            return
        }
        guard let services = peripheral.services else { return }

        for service in services {
            if service.uuid == heartRateServiceUUID {
                peripheral.discoverCharacteristics([heartRateMeasurementUUID], for: service)
            } else if service.uuid == batteryServiceUUID {
                peripheral.discoverCharacteristics([batteryLevelUUID], for: service)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            emitError("Characteristic discovery failed: \(error.localizedDescription)")
            return
        }
        guard let characteristics = service.characteristics else { return }

        for characteristic in characteristics {
            if characteristic.uuid == heartRateMeasurementUUID {
                peripheral.setNotifyValue(true, for: characteristic)
            } else if characteristic.uuid == batteryLevelUUID {
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            emitError("Failed to subscribe to heart rate stream: \(error.localizedDescription)")
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }

        if characteristic.uuid == heartRateMeasurementUUID {
            do {
                let measurement = try HeartRateMeasurement.parse(from: data)
                emitMeasurement(measurement)
            } catch {
                // Ignore transient malformed packets without breaking the live stream.
            }
        } else if characteristic.uuid == batteryLevelUUID, let firstByte = data.first {
            let level = min(100, max(0, Int(firstByte)))
            emitBattery(level)
        }
    }
}

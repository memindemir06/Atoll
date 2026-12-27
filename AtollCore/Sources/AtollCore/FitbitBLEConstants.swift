import Foundation

/// Standard Bluetooth SIG UUID strings and Fitbit Air discovery helpers.
public enum FitbitBLEConstants {
    /// Bluetooth SIG Heart Rate Service (0x180D).
    public static let heartRateServiceUUID = "180D"

    /// Bluetooth SIG Heart Rate Measurement Characteristic (0x2A37).
    public static let heartRateMeasurementCharacteristicUUID = "2A37"

    /// Bluetooth SIG Body Sensor Location Characteristic (0x2A38).
    public static let bodySensorLocationCharacteristicUUID = "2A38"

    /// Bluetooth SIG Battery Service (0x180F).
    public static let batteryServiceUUID = "180F"

    /// Bluetooth SIG Battery Level Characteristic (0x2A19).
    public static let batteryLevelCharacteristicUUID = "2A19"

    /// CoreBluetooth state preservation & restoration identifier.
    public static let centralRestorationIdentifier = "com.atoll.fitbit.ble.central"

    /// UserDefaults key for persisting the last connected peripheral UUID.
    public static let lastPeripheralUUIDKey = "atoll.lastPeripheralUUID"

    /// UserDefaults key for persisting the last connected peripheral name.
    public static let lastPeripheralNameKey = "atoll.lastPeripheralName"

    /// Returns true if a BLE peripheral name looks like a Fitbit device (especially Fitbit Air).
    public static func isLikelyFitbitDevice(name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return false
        }
        let lower = name.lowercased()
        return lower.contains("fitbit") || lower.contains("air")
    }
}

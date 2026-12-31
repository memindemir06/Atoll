import Foundation

/// Sensor contact status decoded from bits 1–2 of the Bluetooth SIG Heart Rate Measurement flags byte.
public enum SensorContactStatus: String, Codable, Hashable, Sendable {
    case notSupported
    case notDetected
    case detected

    /// True when the sensor either confirms skin contact or does not report contact status.
    public var isUsable: Bool {
        self != .notDetected
    }
}

/// Errors produced when decoding a Bluetooth SIG Heart Rate Measurement (0x2A37) payload.
public enum HeartRatePacketError: Error, Equatable, Sendable {
    case emptyPayload
    case truncatedHeartRate
    case truncatedEnergyExpended
    case truncatedRRInterval
}

/// Decoded Bluetooth SIG Heart Rate Measurement (UUID 0x2A37) packet.
public struct HeartRateMeasurement: Equatable, Hashable, Codable, Sendable {
    /// Heart rate in beats per minute (BPM).
    public let bpm: Int

    /// Skin contact status reported by the optical sensor.
    public let sensorContact: SensorContactStatus

    /// Optional cumulative energy expended in kilojoules (kJ).
    public let energyExpendedKJ: Int?

    /// Optional RR-intervals in milliseconds (converted from 1/1024 second units).
    public let rrIntervalsMS: [Double]

    /// Timestamp when the measurement was decoded.
    public let timestamp: Date

    public init(
        bpm: Int,
        sensorContact: SensorContactStatus,
        energyExpendedKJ: Int? = nil,
        rrIntervalsMS: [Double] = [],
        timestamp: Date = Date()
    ) {
        self.bpm = bpm
        self.sensorContact = sensorContact
        self.energyExpendedKJ = energyExpendedKJ
        self.rrIntervalsMS = rrIntervalsMS
        self.timestamp = timestamp
    }

    /// Parses raw bytes from the Bluetooth SIG Heart Rate Measurement characteristic (0x2A37).
    ///
    /// Spec layout (GATT Specification Supplement — Heart Rate Measurement):
    /// - Byte 0: Flags
    ///   - Bit 0: Heart Rate Value Format (0 = UInt8, 1 = UInt16 LE)
    ///   - Bits 1–2: Sensor Contact Status (00/01 = not supported, 10 = not detected, 11 = detected)
    ///   - Bit 3: Energy Expended Status (1 = UInt16 LE follows)
    ///   - Bit 4: RR-Interval Status (1 = one or more UInt16 LE values in 1/1024 s follow)
    public static func parse(from data: Data, timestamp: Date = Date()) throws -> HeartRateMeasurement {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else {
            throw HeartRatePacketError.emptyPayload
        }

        let flags = bytes[0]
        let isUInt16Format = (flags & 0x01) != 0
        let contactBits = (flags >> 1) & 0x03
        let hasEnergyExpended = (flags & 0x08) != 0
        let hasRRIntervals = (flags & 0x10) != 0

        let sensorContact: SensorContactStatus
        switch contactBits {
        case 0b10:
            sensorContact = .notDetected
        case 0b11:
            sensorContact = .detected
        default:
            sensorContact = .notSupported
        }

        var index = 1
        let bpm: Int
        if isUInt16Format {
            guard bytes.count >= index + 2 else {
                throw HeartRatePacketError.truncatedHeartRate
            }
            let raw = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            bpm = Int(raw)
            index += 2
        } else {
            guard bytes.count >= index + 1 else {
                throw HeartRatePacketError.truncatedHeartRate
            }
            bpm = Int(bytes[index])
            index += 1
        }

        var energyExpendedKJ: Int? = nil
        if hasEnergyExpended {
            guard bytes.count >= index + 2 else {
                throw HeartRatePacketError.truncatedEnergyExpended
            }
            let rawEnergy = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            energyExpendedKJ = Int(rawEnergy)
            index += 2
        }

        var rrIntervalsMS: [Double] = []
        if hasRRIntervals {
            let remaining = bytes.count - index
            guard remaining >= 2, remaining % 2 == 0 else {
                throw HeartRatePacketError.truncatedRRInterval
            }
            while index + 1 < bytes.count {
                let rawRR = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                let ms = (Double(rawRR) / 1024.0) * 1000.0
                rrIntervalsMS.append(ms)
                index += 2
            }
        }

        return HeartRateMeasurement(
            bpm: bpm,
            sensorContact: sensorContact,
            energyExpendedKJ: energyExpendedKJ,
            rrIntervalsMS: rrIntervalsMS,
            timestamp: timestamp
        )
    }
}

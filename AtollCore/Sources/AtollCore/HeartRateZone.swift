import Foundation

/// Configurable heart rate zone thresholds as fractions of maximum heart rate.
public struct HeartRateZoneConfiguration: Codable, Hashable, Sendable {
    public var maxHeartRate: Int
    public var warmUpMinRatio: Double
    public var fatBurnMinRatio: Double
    public var cardioMinRatio: Double
    public var peakMinRatio: Double
    public var maximumMinRatio: Double

    public static let `default` = HeartRateZoneConfiguration(
        maxHeartRate: 190,
        warmUpMinRatio: 0.50,
        fatBurnMinRatio: 0.60,
        cardioMinRatio: 0.70,
        peakMinRatio: 0.80,
        maximumMinRatio: 0.90
    )

    public init(
        maxHeartRate: Int = 190,
        warmUpMinRatio: Double = 0.50,
        fatBurnMinRatio: Double = 0.60,
        cardioMinRatio: Double = 0.70,
        peakMinRatio: Double = 0.80,
        maximumMinRatio: Double = 0.90
    ) {
        self.maxHeartRate = max(120, min(220, maxHeartRate))
        let z1 = max(0.35, min(0.65, warmUpMinRatio))
        let z2 = max(z1 + 0.05, min(0.75, fatBurnMinRatio))
        let z3 = max(z2 + 0.05, min(0.85, cardioMinRatio))
        let z4 = max(z3 + 0.05, min(0.92, peakMinRatio))
        let z5 = max(z4 + 0.04, min(0.98, maximumMinRatio))
        self.warmUpMinRatio = z1
        self.fatBurnMinRatio = z2
        self.cardioMinRatio = z3
        self.peakMinRatio = z4
        self.maximumMinRatio = z5
    }

    public func bpmRange(for zone: HeartRateZone) -> ClosedRange<Int> {
        let m = Double(maxHeartRate)
        switch zone {
        case .resting:
            return 0...max(0, Int(m * warmUpMinRatio) - 1)
        case .warmUp:
            return Int(m * warmUpMinRatio)...max(Int(m * warmUpMinRatio), Int(m * fatBurnMinRatio) - 1)
        case .fatBurn:
            return Int(m * fatBurnMinRatio)...max(Int(m * fatBurnMinRatio), Int(m * cardioMinRatio) - 1)
        case .cardio:
            return Int(m * cardioMinRatio)...max(Int(m * cardioMinRatio), Int(m * peakMinRatio) - 1)
        case .peak:
            return Int(m * peakMinRatio)...max(Int(m * peakMinRatio), Int(m * maximumMinRatio) - 1)
        case .maximum:
            return Int(m * maximumMinRatio)...maxHeartRate
        }
    }
}

/// Standard 5-zone heart rate classification based on percentage of maximum heart rate.
public enum HeartRateZone: Int, CaseIterable, Codable, Hashable, Sendable {
    case resting = 0
    case warmUp = 1
    case fatBurn = 2
    case cardio = 3
    case peak = 4
    case maximum = 5

    public var title: String {
        switch self {
        case .resting: return "Resting"
        case .warmUp: return "Warm Up"
        case .fatBurn: return "Fat Burn"
        case .cardio: return "Cardio"
        case .peak: return "Peak"
        case .maximum: return "Max"
        }
    }

    public var shortLabel: String {
        switch self {
        case .resting: return "REST"
        case .warmUp: return "Z1"
        case .fatBurn: return "Z2"
        case .cardio: return "Z3"
        case .peak: return "Z4"
        case .maximum: return "Z5"
        }
    }

    /// Classifies a BPM value using the default 5-zone thresholds for a given max heart rate.
    public static func classify(bpm: Int, maxHeartRate: Int) -> HeartRateZone {
        let config = HeartRateZoneConfiguration(maxHeartRate: maxHeartRate)
        return classify(bpm: bpm, configuration: config)
    }

    /// Classifies a BPM value using configurable zone thresholds.
    public static func classify(bpm: Int, configuration: HeartRateZoneConfiguration) -> HeartRateZone {
        guard bpm > 0 else { return .resting }
        let safeMax = max(100, min(230, configuration.maxHeartRate))
        let ratio = Double(bpm) / Double(safeMax)

        if ratio < configuration.warmUpMinRatio {
            return .resting
        } else if ratio < configuration.fatBurnMinRatio {
            return .warmUp
        } else if ratio < configuration.cardioMinRatio {
            return .fatBurn
        } else if ratio < configuration.peakMinRatio {
            return .cardio
        } else if ratio < configuration.maximumMinRatio {
            return .peak
        } else {
            return .maximum
        }
    }

    /// Progress fraction from 0.0 to 1.0 relative to max heart rate (for gauges/bars).
    public static func intensityFraction(bpm: Int, maxHeartRate: Int) -> Double {
        guard bpm > 0 else { return 0.0 }
        let safeMax = max(100, min(230, maxHeartRate))
        return min(1.0, max(0.0, Double(bpm) / Double(safeMax)))
    }
}

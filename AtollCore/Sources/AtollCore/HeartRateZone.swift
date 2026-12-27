import Foundation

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

    /// Classifies a BPM value given the user's maximum heart rate (clamped to a safe range).
    public static func classify(bpm: Int, maxHeartRate: Int) -> HeartRateZone {
        guard bpm > 0 else { return .resting }
        let safeMax = max(100, min(230, maxHeartRate))
        let ratio = Double(bpm) / Double(safeMax)

        switch ratio {
        case ..<0.50:
            return .resting
        case 0.50..<0.60:
            return .warmUp
        case 0.60..<0.70:
            return .fatBurn
        case 0.70..<0.80:
            return .cardio
        case 0.80..<0.90:
            return .peak
        default:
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

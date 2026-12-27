import SwiftUI

public extension HeartRateZone {
    /// High-contrast semantic tint tuned for both OLED Dynamic Island and dark dashboard cards.
    var tintColor: Color {
        switch self {
        case .resting:
            return Color(red: 0.45, green: 0.72, blue: 0.98)
        case .warmUp:
            return Color(red: 0.25, green: 0.85, blue: 0.76)
        case .fatBurn:
            return Color(red: 0.30, green: 0.86, blue: 0.46)
        case .cardio:
            return Color(red: 1.00, green: 0.74, blue: 0.18)
        case .peak:
            return Color(red: 1.00, green: 0.42, blue: 0.22)
        case .maximum:
            return Color(red: 1.00, green: 0.22, blue: 0.37)
        }
    }

    /// SF Symbol representing current heart rate intensity.
    var symbolName: String {
        switch self {
        case .resting, .warmUp:
            return "heart.fill"
        case .fatBurn, .cardio:
            return "waveform.path.ecg"
        case .peak, .maximum:
            return "flame.fill"
        }
    }
}

public extension LiveConnectionState {
    var statusLabel: String {
        switch self {
        case .connected:
            return "Live"
        case .reconnecting:
            return "Reconnecting"
        case .signalStale:
            return "Signal Paused"
        case .disconnected:
            return "Disconnected"
        }
    }

    var statusColor: Color {
        switch self {
        case .connected:
            return Color(red: 0.22, green: 0.88, blue: 0.52)
        case .reconnecting, .signalStale:
            return Color(red: 1.00, green: 0.74, blue: 0.18)
        case .disconnected:
            return Color(red: 1.00, green: 0.32, blue: 0.36)
        }
    }
}

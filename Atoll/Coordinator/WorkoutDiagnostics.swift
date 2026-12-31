import Foundation
import Observation

/// Device-only counters. No audio, transcript, exercise or session identifier.
@MainActor @Observable
final class WorkoutDiagnostics {
    enum Event: String { case speech, text, model }
    private let defaults = UserDefaults.standard
    private(set) var revision = 0

    private func key(_ event: Event) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        return "atoll.local.\(parts.year ?? 0).\(parts.month ?? 0).\(event.rawValue)"
    }

    func count(_ event: Event) -> Int {
        _ = revision
        return defaults.integer(forKey: key(event))
    }

    func record(_ event: Event) {
        defaults.set(count(event) + 1, forKey: key(event))
        revision += 1
    }
}

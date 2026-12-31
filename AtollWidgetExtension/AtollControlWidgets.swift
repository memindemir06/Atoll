import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct StartStrengthControlWidget: ControlWidget {
    static let kind = "com.atoll.control.startStrength"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartWorkoutAppIntent(mode: .quickStrength)) {
                Label("Strength", systemImage: "dumbbell.fill")
            }
        }
        .displayName("Start Strength")
        .description("Launch a strength workout in Atoll.")
    }
}

@available(iOS 18.0, *)
struct StartRunControlWidget: ControlWidget {
    static let kind = "com.atoll.control.startRun"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartWorkoutAppIntent(mode: .run)) {
                Label("Run", systemImage: "figure.run")
            }
        }
        .displayName("Start Run")
        .description("Launch a run session in Atoll.")
    }
}

@available(iOS 18.0, *)
struct StartCardioControlWidget: ControlWidget {
    static let kind = "com.atoll.control.startCardio"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartWorkoutAppIntent(mode: .cardio)) {
                Label("Cardio", systemImage: "heart.circle.fill")
            }
        }
        .displayName("Start Cardio")
        .description("Launch a cardio session in Atoll.")
    }
}

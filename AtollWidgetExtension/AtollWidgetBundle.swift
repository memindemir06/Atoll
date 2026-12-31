import SwiftUI
import WidgetKit

@main
struct AtollWidgetBundle: WidgetBundle {
    var body: some Widget {
        WorkoutLiveActivity()
        if #available(iOS 18.0, *) {
            StartStrengthControlWidget()
            StartRunControlWidget()
            StartCardioControlWidget()
        }
    }
}

import SwiftUI

@main
struct AtollApp: App {
    @State private var coordinator = WorkoutSessionCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView(coordinator: coordinator)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    coordinator.handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    coordinator.handleScenePhaseChange(newPhase)
                }
        }
    }
}

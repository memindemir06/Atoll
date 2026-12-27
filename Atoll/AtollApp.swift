import SwiftUI

@main
struct AtollApp: App {
    @State private var viewModel = HeartRateMonitorViewModel()

    var body: some Scene {
        WindowGroup {
            DashboardView(viewModel: viewModel)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    viewModel.handleDeepLink(url)
                }
        }
    }
}

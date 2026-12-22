#if canImport(SwiftUI)
import SwiftUI

@main
struct SwiftAmbientProApp: App {
    @StateObject private var controller = AppController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainDashboardView()
                .environmentObject(controller)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background {
                controller.journal.flush()
            }
        }
    }
}
#endif

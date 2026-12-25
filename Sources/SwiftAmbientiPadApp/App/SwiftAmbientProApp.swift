#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
final class AppDelegate: NSObject, UIApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ application: UIApplication) {
        onTerminate?()
    }
}
#endif

@main
struct SwiftAmbientProApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @StateObject private var controller = AppController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainDashboardView()
                .environmentObject(controller)
                .preferredColorScheme(.dark)
                .onAppear {
                    #if canImport(UIKit)
                    appDelegate.onTerminate = {
                        controller.onAppWillTerminate()
                    }
                    #endif
                }
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .background:
                controller.handleLifecycleCleanExit(trigger: "scene_background")
            case .inactive:
                controller.handleLifecycleCleanExit(trigger: "scene_inactive")
            case .active:
                controller.journal.markSessionResumed()
            @unknown default:
                break
            }
        }
    }
}
#endif
